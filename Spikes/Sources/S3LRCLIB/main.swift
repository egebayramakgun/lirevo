// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S3 — LRCLIB isabet oranı (docs/spikes/S3.md).
//
// 1. Çözümleme: korpustaki her parça için iTunes Search ile oynatıcının bildireceği meta veri
//    (parça adı, sanatçı, albüm, süre) alınır ve önbelleğe yazılır (iTunes ~20 istek/dk sınırı).
// 2. Sorgu: trd.md §4.2 zinciri — get (ham) → get (normalize) → search + puanlama (eşik 0.75).
// Söz metni diske yazılmaz; yalnız sonuç sınıfı, adım, puan ve gecikmeler kaydedilir.

import Foundation
import SpikeSupport

// MARK: - Modeller

struct CorpusItem: Codable, Sendable {
    var lang: String
    var artist: String
    var title: String
    var tier: String
}

struct Resolved: Codable, Sendable {
    var key: String
    var found: Bool
    var trackName: String?
    var artistName: String?
    var albumName: String?
    var duration: Int?
    /// Ülke mağazası sonuç vermediyse (ör. kr) ABD mağazasına düşüldü.
    var storefrontFallback: Bool?
}

struct LRCLIBRecord: Decodable, Sendable {
    var id: Int
    var trackName: String?
    var artistName: String?
    var albumName: String?
    var duration: Double?
    var instrumental: Bool?
    var hasWordSync: Bool?
    var plainLyrics: String?
    var syncedLyrics: String?

    var hasSynced: Bool { !(syncedLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasPlain: Bool { !(plainLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Enhanced LRC kelime etiketi `<mm:ss.xx>` içeriyor mu?
    var hasWordTags: Bool { (syncedLyrics ?? "").range(of: #"<\d{1,2}:\d{2}\.\d{2,3}>"#, options: .regularExpression) != nil }
}

enum Outcome: String, Codable, Sendable { case synced, plainOnly, instrumental, notFound, unresolved, error }
enum Step: String, Codable, Sendable { case getRaw, getNormalized, search, none }

struct Row: Codable, Sendable {
    var lang: String
    var tier: String
    var artist: String
    var title: String
    var query: Resolved?
    var outcome: Outcome
    var step: Step
    var matchScore: Double?
    var durationDelta: Double?
    var hasWordSync: Bool
    var hasWordTags: Bool
    var searchCandidates: Int?
    var bestSyncedScoreBelowThreshold: Double?
    var normalizedTitleChanged: Bool
    var extraQSearchSynced: Bool?
    /// Yalnız ko: korpustaki özgün (Hangul) ad ve sanatçıyla zincir senkron söz buldu mu?
    var nativeSynced: Bool?
    var errors: [String]
}

// MARK: - Normalizasyon ve puanlama (trd.md §4.2)

enum Normalize {
    static let titlePatterns: [String] = [
        #"\s*[\(\[]\s*(feat\.?|ft\.?|featuring|with)\s[^\)\]]*[\)\]]"#,
        #"\s*[\(\[][^\)\]]*(remaster|remastered|radio edit|single version|album version|mono|stereo|live|bonus track|from\s)[^\)\]]*[\)\]]"#,
        #"\s+-\s+.*(remaster|remastered|radio edit|single version|album version|mono|stereo|live|version|edit).*$"#,
    ]

    static func title(_ s: String) -> String {
        var out = s
        for pattern in titlePatterns {
            out = out.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func firstArtist(_ s: String) -> String {
        let separators = [" & ", ", ", " feat. ", " feat ", " ft. ", " x ", " X ", " with ", "、"]
        var out = s
        for sep in separators {
            if let r = out.range(of: sep) { out = String(out[..<r.lowerBound]) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Karşılaştırma anahtarı: küçük harf, aksan ve genişlik duyarsız, harf/rakam dışı atılır.
    static func key(_ s: String) -> [Character] {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return Array(folded.filter { $0.isLetter || $0.isNumber })
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let x = key(a), y = key(b)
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

    static func durationScore(_ delta: Double?) -> Double {
        guard let d = delta.map(abs) else { return 0.5 }
        if d <= 2 { return 1 }
        if d >= 10 { return 0 }
        return 1 - (d - 2) / 8
    }

    static func score(record: LRCLIBRecord, title: String, artist: String, duration: Int?) -> (Double, Double?) {
        let t = max(similarity(record.trackName ?? "", title), similarity(Normalize.title(record.trackName ?? ""), title))
        let a = max(similarity(record.artistName ?? "", artist), similarity(firstArtist(record.artistName ?? ""), artist))
        let delta = zip2(record.duration, duration.map(Double.init)).map { $0 - $1 }
        return (0.5 * t + 0.3 * a + 0.2 * durationScore(delta), delta)
    }

    static func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
        guard let a, let b else { return nil }
        return (a, b)
    }
}

// MARK: - HTTP

let arguments = Arguments(CommandLine.arguments)
let userAgent = arguments.string("--user-agent") ?? "lirevo-spikes/0.1 (+https://github.com/egebayramakgun/lirevo)"
let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 4
    config.httpAdditionalHeaders = ["User-Agent": userAgent]
    return URLSession(configuration: config)
}()

actor Metrics {
    var latencies: [String: [Double]] = [:]
    var statusCounts: [String: Int] = [:]
    func record(_ endpoint: String, latency: Double, status: Int) {
        latencies[endpoint, default: []].append(latency)
        statusCounts["\(endpoint):\(status)", default: 0] += 1
    }
}
let metrics = Metrics()

struct HTTPError: Error, CustomStringConvertible { var description: String }

func fetch(_ endpoint: String, _ url: URL, retries: Int = 1) async throws -> (Data, Int) {
    var attempt = 0
    while true {
        let start = now()
        do {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            await metrics.record(endpoint, latency: now() - start, status: status)
            if (status == 429 || status >= 500) && attempt < retries {
                attempt += 1
                try await Task.sleep(for: .seconds(status == 429 ? 60 : 2))
                continue
            }
            return (data, status)
        } catch {
            await metrics.record(endpoint, latency: now() - start, status: -1)
            if attempt < retries { attempt += 1; continue }
            throw error
        }
    }
}

func url(_ base: String, _ items: [(String, String?)]) -> URL {
    var c = URLComponents(string: base)!
    c.queryItems = items.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
    return c.url!
}

// MARK: - 1. Çözümleme (iTunes Search)

let storefront = ["tr": "tr", "en": "us", "es": "es", "ja": "jp", "ko": "kr"]

struct ITunesResponse: Decodable {
    struct Item: Decodable {
        var trackName: String?
        var artistName: String?
        var collectionName: String?
        var trackTimeMillis: Int?
    }
    var results: [Item]
}

func resolve(_ item: CorpusItem) async throws -> Resolved {
    let key = "\(item.lang)|\(item.artist)|\(item.title)"
    func query(_ country: String) async throws -> [ITunesResponse.Item] {
        let u = url("https://itunes.apple.com/search", [
            ("term", "\(item.artist) \(item.title)"), ("entity", "song"), ("limit", "10"), ("country", country),
        ])
        let (data, status) = try await fetch("itunes", u, retries: 2)
        guard status == 200 else { throw HTTPError(description: "itunes \(status)") }
        return try JSONDecoder().decode(ITunesResponse.self, from: data).results
    }
    func make(_ r: ITunesResponse.Item, fallback: Bool) -> Resolved {
        Resolved(
            key: key, found: true, trackName: r.trackName, artistName: r.artistName, albumName: r.collectionName,
            duration: r.trackTimeMillis.map { Int(($0 + 500) / 1000) }, storefrontFallback: fallback)
    }
    let results = try await query(storefront[item.lang] ?? "us")
    if results.isEmpty {
        // Mağaza yok (kr): ABD mağazası Hangul aramayı bulur ama adı İngilizce döndürür;
        // ad karşılaştırılamadığı için ilk sonuç alınır ve elle denetlenir.
        try await Task.sleep(for: itunesPause)
        guard let first = try await query("us").first else { return Resolved(key: key, found: false) }
        return make(first, fallback: true)
    }
    let scored = results.map { r -> (ITunesResponse.Item, Double) in
        let s = 0.6 * Normalize.similarity(Normalize.title(r.trackName ?? ""), item.title)
            + 0.4 * Normalize.similarity(Normalize.firstArtist(r.artistName ?? ""), Normalize.firstArtist(item.artist))
        return (r, s)
    }
    guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 0.6 else {
        return Resolved(key: key, found: false)
    }
    return make(best.0, fallback: false)
}

// MARK: - 2. LRCLIB zinciri

func get(artist: String, title: String, album: String?, duration: Int?) async throws -> LRCLIBRecord? {
    let u = url("https://lrclib.net/api/get", [
        ("artist_name", artist), ("track_name", title), ("album_name", album), ("duration", duration.map(String.init)),
    ])
    let (data, status) = try await fetch("get", u)
    if status == 404 { return nil }
    guard status == 200 else { throw HTTPError(description: "get \(status)") }
    return try JSONDecoder().decode(LRCLIBRecord.self, from: data)
}

func search(_ items: [(String, String?)]) async throws -> [LRCLIBRecord] {
    let (data, status) = try await fetch("search", url("https://lrclib.net/api/search", items))
    guard status == 200 else { throw HTTPError(description: "search \(status)") }
    return try JSONDecoder().decode([LRCLIBRecord].self, from: data)
}

let pause: Duration = .milliseconds(arguments.int("--pause-ms", default: 250))
let itunesPause = Duration.milliseconds(arguments.int("--itunes-pause-ms", default: 3200))

/// Zincirin sade hâli (get → search), yalnız senkron söz bulunup bulunmadığını döndürür.
func syncedExists(artist: String, title: String, duration: Int?) async throws -> Bool {
    if let r = try await get(artist: artist, title: title, album: nil, duration: duration), r.hasSynced { return true }
    try await Task.sleep(for: pause)
    let candidates = try await search([("track_name", title), ("artist_name", artist)])
    return candidates.filter(\.hasSynced).contains {
        Normalize.score(record: $0, title: title, artist: artist, duration: duration).0 >= 0.75
    }
}

func evaluate(_ item: CorpusItem, _ q: Resolved) async -> Row {
    var row = Row(
        lang: item.lang, tier: item.tier, artist: item.artist, title: item.title, query: q,
        outcome: .notFound, step: .none, hasWordSync: false, hasWordTags: false,
        normalizedTitleChanged: false, errors: [])
    guard q.found, let title = q.trackName, let artist = q.artistName else {
        row.outcome = .unresolved
        return row
    }
    let normTitle = Normalize.title(title), normArtist = Normalize.firstArtist(artist)
    row.normalizedTitleChanged = normTitle != title || normArtist != artist
    var plainFallback = false, instrumental = false

    func accept(_ r: LRCLIBRecord, _ step: Step) -> Bool {
        if r.instrumental == true { instrumental = true; return false }
        guard r.hasSynced else { if r.hasPlain { plainFallback = true }; return false }
        let (s, delta) = Normalize.score(record: r, title: normTitle, artist: normArtist, duration: q.duration)
        row.outcome = .synced; row.step = step; row.matchScore = s; row.durationDelta = delta
        row.hasWordSync = r.hasWordSync ?? false; row.hasWordTags = r.hasWordTags
        return true
    }

    do {
        if let r = try await get(artist: artist, title: title, album: q.albumName, duration: q.duration), accept(r, .getRaw) {
            return row
        }
        try await Task.sleep(for: pause)
        if row.normalizedTitleChanged,
           let r = try await get(artist: normArtist, title: normTitle, album: q.albumName, duration: q.duration),
           accept(r, .getNormalized) {
            return row
        }
        try await Task.sleep(for: pause)
        let candidates = try await search([("track_name", normTitle), ("artist_name", normArtist)])
        row.searchCandidates = candidates.count
        let scored = candidates.filter(\.hasSynced).map { ($0, Normalize.score(record: $0, title: normTitle, artist: normArtist, duration: q.duration).0) }
        if let best = scored.max(by: { $0.1 < $1.1 }) {
            if best.1 >= 0.75, accept(best.0, .search) { return row }
            row.bestSyncedScoreBelowThreshold = best.1
        }
        if candidates.contains(where: { $0.instrumental == true }) { instrumental = true }
        if candidates.contains(where: \.hasPlain) { plainFallback = true }

        // Zincirde olmayan ek deneme: serbest metin araması (tasarım girdisi, ana orana sayılmaz).
        try await Task.sleep(for: pause)
        let free = try await search([("q", "\(normArtist) \(normTitle)")])
        row.extraQSearchSynced = free.filter(\.hasSynced).contains {
            Normalize.score(record: $0, title: normTitle, artist: normArtist, duration: q.duration).0 >= 0.75
        }
    } catch {
        row.errors.append(String(describing: error))
        row.outcome = .error
        return row
    }
    row.outcome = plainFallback ? .plainOnly : (instrumental ? .instrumental : .notFound)
    return row
}

// MARK: - Çalıştırma

let corpusPath = arguments.string("--corpus") ?? "Spikes/Data/s3-corpus.json"
let resolvedPath = arguments.string("--resolved") ?? "Spikes/Data/s3-resolved.json"
let corpus = try JSONDecoder().decode([CorpusItem].self, from: Data(contentsOf: URL(fileURLWithPath: corpusPath)))
var cache: [String: Resolved] = [:]
if let data = try? Data(contentsOf: URL(fileURLWithPath: resolvedPath)),
   let list = try? JSONDecoder().decode([Resolved].self, from: data) {
    for r in list { cache[r.key] = r }
}

log("Korpus: \(corpus.count) parça, önbellekte çözümlenmiş: \(cache.count)")
for (i, item) in corpus.enumerated() {
    let key = "\(item.lang)|\(item.artist)|\(item.title)"
    guard cache[key] == nil else { continue }
    do {
        cache[key] = try await resolve(item)
        log("[\(i + 1)/\(corpus.count)] çözüldü: \(cache[key]!.found ? "evet" : "HAYIR")  \(key)")
    } catch {
        log("[\(i + 1)/\(corpus.count)] çözümleme hatası: \(error)  \(key)")
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(cache.values.sorted { $0.key < $1.key }).write(to: URL(fileURLWithPath: resolvedPath))
    try await Task.sleep(for: itunesPause)
}

if arguments.flag("--resolve-only") { exit(0) }

var rows: [Row] = []
for (i, item) in corpus.enumerated() {
    let key = "\(item.lang)|\(item.artist)|\(item.title)"
    var row = await evaluate(item, cache[key] ?? Resolved(key: key, found: false))
    if item.lang == "ko", let q = cache[key], q.found {
        try await Task.sleep(for: pause)
        row.nativeSynced = try? await syncedExists(artist: item.artist, title: item.title, duration: q.duration)
    }
    rows.append(row)
    log("[\(i + 1)/\(corpus.count)] \(row.outcome.rawValue) \(row.step.rawValue)  \(key)")
    try await Task.sleep(for: pause)
}

// MARK: - Özet

struct Group: Codable {
    var total: Int
    var resolved: Int
    var synced: Int
    var plainOnly: Int
    var instrumental: Int
    var notFound: Int
    var errors: Int
    var syncedRateOfResolved: Double
    var steps: [String: Int]
    var wordSync: Int
    var wordTags: Int
}

func group(_ rs: [Row]) -> Group {
    let resolved = rs.filter { $0.outcome != .unresolved }
    let synced = rs.filter { $0.outcome == .synced }
    return Group(
        total: rs.count, resolved: resolved.count, synced: synced.count,
        plainOnly: rs.filter { $0.outcome == .plainOnly }.count,
        instrumental: rs.filter { $0.outcome == .instrumental }.count,
        notFound: rs.filter { $0.outcome == .notFound }.count,
        errors: rs.filter { $0.outcome == .error }.count,
        syncedRateOfResolved: resolved.isEmpty ? 0 : Double(synced.count) / Double(resolved.count),
        steps: Dictionary(grouping: synced, by: { $0.step.rawValue }).mapValues(\.count),
        wordSync: synced.filter(\.hasWordSync).count,
        wordTags: synced.filter(\.hasWordTags).count)
}

struct Summary: Codable {
    var spike = "M0-S3"
    var environment = EnvironmentInfo.current()
    var userAgent: String
    var overall: Group
    var byLanguage: [String: Group]
    var byTier: [String: Group]
    var extraQSearchRecovers: Int
    var koNativeSynced: Int
    var storefrontFallbacks: Int
    var belowThresholdScores: [Double]
    var syncedMatchScore: Stats
    var syncedDurationDeltaAbs: Stats
    var latency: [String: Stats]
    var statusCounts: [String: Int]
    var rows: [Row]
}

let summary = Summary(
    userAgent: userAgent,
    overall: group(rows),
    byLanguage: Dictionary(grouping: rows, by: \.lang).mapValues(group),
    byTier: Dictionary(grouping: rows, by: \.tier).mapValues(group),
    extraQSearchRecovers: rows.filter { $0.extraQSearchSynced == true }.count,
    koNativeSynced: rows.filter { $0.nativeSynced == true }.count,
    storefrontFallbacks: rows.filter { $0.query?.storefrontFallback == true }.count,
    belowThresholdScores: rows.compactMap(\.bestSyncedScoreBelowThreshold).sorted(),
    syncedMatchScore: Stats(rows.compactMap(\.matchScore)),
    syncedDurationDeltaAbs: Stats(rows.compactMap(\.durationDelta).map(abs)),
    latency: await metrics.latencies.mapValues { Stats($0) },
    statusCounts: await metrics.statusCounts,
    rows: rows)

Report.write(summary, to: arguments.string("--out"))
let o = summary.overall
log(String(format: "Senkron isabet: %d/%d çözümlenen (%.1f%%), yalnız düz metin %d, enstrümantal %d, yok %d, hata %d, çözümlenemeyen %d",
           o.synced, o.resolved, o.syncedRateOfResolved * 100, o.plainOnly, o.instrumental, o.notFound, o.errors, o.total - o.resolved))
for lang in ["tr", "en", "es", "ja", "ko"] {
    if let g = summary.byLanguage[lang] {
        log(String(format: "  %@: %d/%d (%.1f%%)", lang, g.synced, g.resolved, g.syncedRateOfResolved * 100))
    }
}
