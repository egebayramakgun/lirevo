// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os

extension SubsystemID {
    /// LRCLIB söz kaynağı (Sistem Durumu "Söz kaynağı" satırına katkı).
    public static let lrclib = SubsystemID("lyrics.lrclib")
}

/// LRCLIB (docs/trd.md §4.2, docs/backend_schema.md §7.1, docs/spikes/S3.md).
///
/// Adımlar, ilk **zamanlı** sonuçta durur:
/// 1. `GET /api/get` ham meta veriyle (sanatçı, parça, albüm, süre).
/// 2. Başlık veya sanatçı normalize edilince değiştiyse aynı istek normalize değerlerle.
/// 3. `GET /api/search?track_name&artist_name` (normalize) + puanlama: başlık 0,5 + sanatçı 0,3 + süre 0,2, eşik 0,75.
///    |Δsüre| > 3 sn aday puanlanmadan elenir (aynı adlı canlı kayıt). Benzerlik, başlık ve sanatçının
///    `titleVariants`/`artistVariants` biçimleri arasında en yükseğidir.
///
/// Sonuç biçimi: kelime zamanı varsa `lyricsfile` (exact), yoksa `syncedLyrics` (LRC), yoksa `plainLyrics`
/// (senkronsuz; zincir başka kaynakta zamanlı söz arar). `instrumental: true` → enstrümantal.
///
/// Hatalar: zaman aşımı/5xx bir kez yeniden denenir. 429 ve (yeniden denemeden sonra) 5xx → sağlayıcı 10 dk
/// `degraded`; bu sürede istek gönderilmez, `rateLimited` fırlatılır (negatif önbelleğe yazılmaz).
public actor LRCLIBProvider: LyricsProvider {
    public nonisolated let id = ProviderID.lrclib
    public nonisolated let priority = 10

    public static let baseURL = URL(string: "https://lrclib.net/api")!
    public static let acceptScore = 0.75
    public static let durationTolerance: TimeInterval = 3

    /// Bulunan sonucun hangi adımdan geldiği (teşhis, LirevoBench).
    public enum Step: String, Sendable, Codable {
        case getRaw, getNormalized, search
    }

    public struct Lookup: Sendable {
        public var result: LyricsResult?
        public var step: Step?
        /// Arama adımında puanlanan aday sayısı (süre elemesinden sonra).
        public var searchCandidates: Int?
        public var score: Double?
    }

    private let fetchHTTP: HTTPFetch
    private let baseURL: URL
    private let degradedDuration: TimeInterval
    private let retryDelay: Duration
    private let now: @Sendable () -> Date
    private let eventBus: EventBus?
    private var degradedUntil: Date?
    private var degradedReason = ""
    private let logger = Log.logger(.lyrics)

    public init(fetch: @escaping HTTPFetch, baseURL: URL = LRCLIBProvider.baseURL, degradedDuration: TimeInterval = 600,
                retryDelay: Duration = .seconds(1), eventBus: EventBus? = nil, now: @escaping @Sendable () -> Date = Date.init) {
        self.fetchHTTP = fetch
        self.baseURL = baseURL
        self.degradedDuration = degradedDuration
        self.retryDelay = retryDelay
        self.eventBus = eventBus
        self.now = now
    }

    /// Gerçek ağ: `User-Agent` = `AppInfo.userAgent`, 4 sn zaman aşımı.
    public init(userAgent: String, eventBus: EventBus? = nil) {
        self.init(fetch: HTTP.session(userAgent: userAgent, timeout: 4), eventBus: eventBus)
    }

    /// Sistem Durumu için (`LyricsProvider.id` ile `HealthReporting.id` çakıştığı için ayrı nesne).
    public nonisolated var healthReporter: LRCLIBHealth { LRCLIBHealth(provider: self) }

    public var health: HealthState {
        if let until = degradedUntil, until > now() { return .degraded(reason: degradedReason) }
        return .ok
    }

    public func fetch(_ query: TrackQuery) async throws -> LyricsResult? {
        try await lookup(query).result
    }

    public func lookup(_ query: TrackQuery) async throws -> Lookup {
        if let until = degradedUntil {
            if until > now() { throw LyricsProviderError.rateLimited }
            degradedUntil = nil
            eventBus?.publish(HealthChanged(subsystem: .lrclib, state: .ok))
        }
        var fallback: (LyricsResult, Step)?

        func consider(_ record: Record, _ step: Step) throws -> LyricsResult? {
            if let d = record.duration, query.duration > 0, abs(d - query.duration) > Self.durationTolerance { return nil }
            guard let result = Self.result(from: record, query: query) else { return nil }
            if result.isUsable { return result }
            if fallback == nil { fallback = (result, step) }
            return nil
        }

        // 1. Ham get.
        if let record = try await get(artist: query.artist, title: query.title, album: query.album, duration: query.duration),
           let result = try consider(record, .getRaw) {
            return Lookup(result: result, step: .getRaw)
        }
        // 2. Normalize get (yalnız ad değiştiyse).
        let title = TrackIdentity.cleanedTitle(query.title), artist = TrackIdentity.primaryArtist(query.artist)
        if title != query.title || artist != query.artist,
           let record = try await get(artist: artist, title: title, album: query.album, duration: query.duration),
           let result = try consider(record, .getNormalized) {
            return Lookup(result: result, step: .getNormalized)
        }
        // 3. Arama + puanlama.
        let candidates = try await search(title: title, artist: artist).filter { record in
            guard let d = record.duration, query.duration > 0 else { return true }
            return abs(d - query.duration) <= Self.durationTolerance
        }
        let scored = candidates.map { ($0, Self.score($0, query: query)) }.sorted { $0.1 > $1.1 }
        for (record, score) in scored where score >= Self.acceptScore {
            if let result = try consider(record, .search) {
                return Lookup(result: result, step: .search, searchCandidates: candidates.count, score: score)
            }
        }
        if let (result, step) = fallback {
            return Lookup(result: result, step: step, searchCandidates: candidates.count)
        }
        return Lookup(result: nil, step: nil, searchCandidates: candidates.count)
    }

    // MARK: Puanlama

    /// 0,5 × başlık + 0,3 × sanatçı + 0,2 × süre (docs/trd.md §4.2).
    static func score(_ record: Record, query: TrackQuery) -> Double {
        let t = bestSimilarity(TrackIdentity.titleVariants(record.trackName ?? ""), TrackIdentity.titleVariants(query.title))
        let a = bestSimilarity(TrackIdentity.artistVariants(record.artistName ?? ""), TrackIdentity.artistVariants(query.artist))
        let delta = record.duration.flatMap { d in query.duration > 0 ? d - query.duration : nil }
        return 0.5 * t + 0.3 * a + 0.2 * durationScore(delta)
    }

    static func bestSimilarity(_ xs: [String], _ ys: [String]) -> Double {
        var best = 0.0
        for x in xs { for y in ys { best = max(best, similarity(x, y)) } }
        return best
    }

    /// 1 − Levenshtein / uzun olanın uzunluğu, `TrackIdentity.key` üzerinde.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(TrackIdentity.key(a)), y = Array(TrackIdentity.key(b))
        if x.isEmpty && y.isEmpty { return 1 }
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// |Δ| ≤ 2 sn → 1, ≥ 10 sn → 0, arası doğrusal; bilinmiyorsa 0,5.
    static func durationScore(_ delta: TimeInterval?) -> Double {
        guard let d = delta.map(abs) else { return 0.5 }
        if d <= 2 { return 1 }
        if d >= 10 { return 0 }
        return 1 - (d - 2) / 8
    }

    // MARK: Kayıt → sonuç

    struct Record: Decodable, Sendable, Equatable {
        var id: Int?
        var trackName: String?
        var artistName: String?
        var albumName: String?
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
        var hasWordSync: Bool?
        var lyricsfile: String?
    }

    static func result(from record: Record, query: TrackQuery) -> LyricsResult? {
        let ref = record.id.map(String.init)
        if record.instrumental == true {
            return LyricsResult(provider: .lrclib, providerRef: ref, raw: "", parsed: ParsedLyrics(format: .plain, lines: []),
                                isInstrumental: true, duration: record.duration)
        }
        // Kelime zamanı: lyricsfile; ayrıştırılamazsa syncedLyrics'e düşülür (docs/spikes/S3.md).
        if record.hasWordSync == true, let file = record.lyricsfile, let parsed = try? LyricsfileParser.parse(file), parsed.hasWordTiming {
            return LyricsResult(provider: .lrclib, providerRef: ref, raw: file, parsed: parsed, duration: record.duration)
        }
        if let synced = record.syncedLyrics, let parsed = try? LRCParser.parse(synced) {
            // Dil yalnız lyricsfile üst verisinde.
            let language = record.lyricsfile.flatMap { try? LyricsfileParser.parse($0) }?.metadata["language"]
            return LyricsResult(provider: .lrclib, providerRef: ref, raw: synced, parsed: parsed, language: language,
                                duration: record.duration)
        }
        if let plain = record.plainLyrics, let parsed = try? PlainTextParser.parse(plain) {
            return LyricsResult(provider: .lrclib, providerRef: ref, raw: plain, parsed: parsed, duration: record.duration)
        }
        return nil
    }

    // MARK: HTTP

    private func get(artist: String, title: String, album: String?, duration: TimeInterval) async throws -> Record? {
        var items = [URLQueryItem(name: "artist_name", value: artist), URLQueryItem(name: "track_name", value: title)]
        if let album, !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        let (data, status) = try await request("get", items)
        if status == 404 { return nil }
        do {
            return try JSONDecoder().decode(Record.self, from: data)
        } catch {
            throw LyricsProviderError.server(status)
        }
    }

    private func search(title: String, artist: String) async throws -> [Record] {
        let (data, status) = try await request("search", [
            URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist),
        ])
        if status == 404 { return [] }
        do {
            return try JSONDecoder().decode([Record].self, from: data)
        } catch {
            throw LyricsProviderError.server(status)
        }
    }

    /// 200/404 döner; diğer durumlar hata. Zaman aşımı ve 5xx bir kez yeniden denenir.
    private func request(_ endpoint: String, _ items: [URLQueryItem]) async throws -> (Data, Int) {
        let url = Self.url(baseURL.appending(path: endpoint), items)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await fetchHTTP(request)
                let status = response.statusCode
                if status == 200 || status == 404 { return (data, status) }
                if status == 429 {
                    degrade(reason: "rateLimited")
                    throw LyricsProviderError.rateLimited
                }
                if status >= 500, attempt == 0 {
                    attempt += 1
                    try await Task.sleep(for: retryDelay)
                    continue
                }
                if status >= 500 { degrade(reason: "server") }
                throw LyricsProviderError.server(status)
            } catch let error as URLError {
                if error.code == .cancelled || Task.isCancelled { throw CancellationError() }
                if error.code == .timedOut, attempt == 0 {
                    attempt += 1
                    continue
                }
                throw LyricsProviderError.network
            }
        }
    }

    /// Sorgu parametreleri; `+` ayrıca kodlanır (sunucu sorgudaki `+`'yı boşluk sayar).
    static func url(_ base: URL, _ items: [URLQueryItem]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    private func degrade(reason: String) {
        let wasOK = degradedUntil.map { $0 <= now() } ?? true
        degradedUntil = now().addingTimeInterval(degradedDuration)
        degradedReason = reason
        logger.notice("LRCLIB \(Int(self.degradedDuration), privacy: .public) sn kısıtlı: \(reason, privacy: .public)")
        if wasOK { eventBus?.publish(HealthChanged(subsystem: .lrclib, state: .degraded(reason: reason))) }
    }
}

/// `LRCLIBProvider`'ın sağlığı: 429/5xx sonrası 10 dk `degraded`.
public struct LRCLIBHealth: HealthReporting {
    public let id = SubsystemID.lrclib
    let provider: LRCLIBProvider
    public var health: HealthState { get async { await provider.health } }
}
