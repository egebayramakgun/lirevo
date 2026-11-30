// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Persistence
import Testing
@testable import Lyrics

/// Sahte HTTP: yol → yanıt. Her çağrı sayılır.
final class MockHTTP: Sendable {
    enum Reply: Sendable {
        case status(Int, String)
        case error(URLError.Code)
        case wait(Duration)
    }

    private let state = OSAllocatedUnfairLock(initialState: (replies: [String: Reply](), calls: [String]()))

    func set(_ path: String, _ reply: Reply) { state.withLock { $0.replies[path] = reply } }
    var calls: [String] { state.withLock { $0.calls } }

    var fetch: HTTPFetch {
        { [self] request in
            let path = request.url?.path ?? ""
            let reply = state.withLock { s -> Reply? in s.calls.append(path); return s.replies[path] }
            switch reply ?? .status(404, "") {
            case let .status(code, body):
                let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
                return (Data(body.utf8), response)
            case let .error(code):
                throw URLError(code)
            case let .wait(duration):
                try await Task.sleep(for: duration)
                throw URLError(.timedOut)
            }
        }
    }
}

/// HTTP üzerinden ham söz getiren test sağlayıcısı (LRCLIB sağlayıcısının durum kodu sözleşmesiyle aynı).
struct HTTPTextProvider: LyricsProvider {
    let id: ProviderID
    let priority: Int
    let host: String
    let fetchHTTP: HTTPFetch

    func fetch(_ query: TrackQuery) async throws -> LyricsResult? {
        var request = URLRequest(url: URL(string: "https://\(host)/\(query.trackID)")!)
        request.httpMethod = "GET"
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await fetchHTTP(request)
        } catch let error as URLError {
            throw LyricsProviderError.from(error)
        }
        switch response.statusCode {
        case 200:
            let raw = String(decoding: data, as: UTF8.self)
            if raw == "INSTRUMENTAL" {
                return LyricsResult(provider: id, raw: "", parsed: ParsedLyrics(format: .plain, lines: []), isInstrumental: true, duration: query.duration)
            }
            return LyricsResult(provider: id, providerRef: "ref-\(query.trackID.prefix(6))", raw: raw, parsed: try LyricsParser.parse(raw),
                                duration: query.duration)
        case 404: return nil
        case 429: throw LyricsProviderError.rateLimited
        default: throw LyricsProviderError.server(response.statusCode)
        }
    }
}

/// Bulamayan yerel sağlayıcı yerine geçen sahte (öncelik 0).
struct EmptyProvider: LyricsProvider {
    let id = ProviderID.local
    let priority = 0
    func fetch(_ query: TrackQuery) async throws -> LyricsResult? { nil }
}

final class TestClock: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { value.withLock { $0 } }
    func advance(days: Double) { value.withLock { $0 = $0.addingTimeInterval(days * 86_400) } }
}

@Suite struct LyricsChainTests {
    let http = MockHTTP()
    let clock = TestClock()
    let database = AppDatabase.inMemory()
    let query = TrackQuery(title: "Copper Morning - Remastered", artist: "Lirevo Test Ensemble", duration: 182, source: "spotify")
    var path: String { "/" + query.trackID }
    static let synced = "[00:05.00]Copper morning\n[00:09.00]on the stairs\n"

    func chain(_ extra: [any LyricsProvider] = []) -> LyricsChain {
        let remote = HTTPTextProvider(id: .lrclib, priority: 10, host: "lyrics.test", fetchHTTP: http.fetch)
        return LyricsChain(providers: [remote, EmptyProvider()] + extra, cache: CacheProvider(database: database), now: { [clock] in clock.now })
    }

    @Test func foundIsCachedForNinetyDays() async throws {
        http.set(path, .status(200, Self.synced))
        let first = try await chain().resolve(query)
        #expect(first.source == .provider(.lrclib) && first.cached)
        guard case let .found(result) = first.outcome else { Issue.record("bulunamadı"); return }
        #expect(result.parsed.lines.map(\.text) == ["Copper morning", "on the stairs"])

        clock.advance(days: 89)
        let second = try await chain().resolve(query)
        #expect(second.source == .cache && second.outcome == first.outcome)
        #expect(http.calls.count == 1)                               // ağa gidilmedi

        clock.advance(days: 2)                                       // 91. gün: süresi doldu → yeniden sorulur
        _ = try await chain().resolve(query)
        #expect(http.calls.count == 2)

        let record = try #require(try await database.cachedLyrics(trackID: query.trackID))
        #expect(record.status == .found && record.provider == "lrclib" && record.rawFormat == "lrc" && record.timingQuality == "estimated")
        #expect(record.rawPayload == Self.synced && record.durationMs == 182_000)
    }

    @Test func notFoundIsCachedForThreeDays() async throws {
        let first = try await chain().resolve(query)                 // 404
        #expect(first.outcome == .notFound && first.cached && first.failures.isEmpty)
        clock.advance(days: 2.9)
        #expect(try await chain().resolve(query).source == .cache)
        #expect(http.calls.count == 1)
        clock.advance(days: 0.2)
        #expect(try await chain().resolve(query).source == .none)
        #expect(http.calls.count == 2)
    }

    @Test func offlineNeverWritesNegativeCache() async throws {
        http.set(path, .error(.notConnectedToInternet))
        let first = try await chain().resolve(query)
        #expect(first.outcome == .notFound && !first.cached)
        #expect(first.failures == [.lrclib: .network])
        #expect(try await database.cachedLyrics(trackID: query.trackID) == nil)
        // Bağlantı gelince hemen yeniden denenir.
        http.set(path, .status(200, Self.synced))
        let second = try await chain().resolve(query)
        #expect(second.source == .provider(.lrclib) && second.cached)
    }

    @Test func rateLimitAndServerErrorsDoNotWriteNegativeCache() async throws {
        http.set(path, .status(429, ""))
        let limited = try await chain().resolve(query)
        #expect(limited.failures == [.lrclib: .rateLimited] && !limited.cached)
        http.set(path, .status(503, ""))
        let server = try await chain().resolve(query)
        #expect(server.failures == [.lrclib: .server(503)] && !server.cached)
        #expect(try await database.cachedLyrics(trackID: query.trackID) == nil)
    }

    @Test func expiredPositiveEntryIsUsedWhenOffline() async throws {
        http.set(path, .status(200, Self.synced))
        _ = try await chain().resolve(query)
        clock.advance(days: 120)
        http.set(path, .error(.timedOut))
        let offline = try await chain().resolve(query)
        #expect(offline.source == .staleCache && !offline.cached)
        guard case .found = offline.outcome else { Issue.record("eski kayıt kullanılmadı"); return }
    }

    @Test func syncedFromLaterProviderBeatsEarlierUnsynced() async throws {
        http.set(path, .status(200, Self.synced))
        // Önce denenen (öncelik 1) sağlayıcı yalnız düz metin verir.
        let plainHTTP = MockHTTP()
        plainHTTP.set(path, .status(200, "Copper morning\non the stairs"))
        let first = HTTPTextProvider(id: ProviderID(rawValue: "plain"), priority: 1, host: "plain.test", fetchHTTP: plainHTTP.fetch)
        let resolved = try await chain([first]).resolve(query)
        #expect(resolved.source == .provider(.lrclib))
        guard case let .found(result) = resolved.outcome else { Issue.record("zamanlı söz seçilmedi"); return }
        #expect(result.parsed.isSynced)
        #expect(plainHTTP.calls.count == 1)                          // önce düz metin denendi
    }

    @Test func unsyncedOnlyIsReportedAndCachedShortly() async throws {
        http.set(path, .status(200, "Only plain words\nno timing"))
        let first = try await chain().resolve(query)
        guard case let .unsyncedOnly(result) = first.outcome else { Issue.record("senkronsuz değil"); return }
        #expect(!result.parsed.isSynced && first.cached)
        #expect(try await database.cachedLyrics(trackID: query.trackID)?.status == .unsyncedOnly)
        clock.advance(days: 1)
        #expect(try await chain().resolve(query).source == .cache)
        clock.advance(days: 2.5)
        _ = try await chain().resolve(query)
        #expect(http.calls.count == 2)                               // 3 gün sonra zamanlı söz için yeniden sorulur
    }

    @Test func unparsablePayloadSkipsToNextProvider() async throws {
        let brokenHTTP = MockHTTP()
        brokenHTTP.set(path, .status(200, "<tt><body><p begin=\"1s\">unclosed</body></tt>"))
        let broken = HTTPTextProvider(id: ProviderID(rawValue: "broken"), priority: 1, host: "broken.test", fetchHTTP: brokenHTTP.fetch)
        http.set(path, .status(200, Self.synced))
        let resolved = try await chain([broken]).resolve(query)
        #expect(resolved.source == .provider(.lrclib) && resolved.failures.isEmpty)
    }

    @Test func cachedEntryForDifferentDurationIsIgnored() async throws {
        http.set(path, .status(200, Self.synced))
        _ = try await chain().resolve(query)
        var live = query
        live.duration = 182 + 2.5                                    // aynı ad, farklı sürüm
        _ = try await chain().resolve(live)
        #expect(http.calls.count == 2)
        var close = query
        close.duration = 182 + 1.9
        // İkinci çözüm kaydı yeni süreyle (184,5) yazdı; 183,9 yine ±2 içinde.
        #expect(try await chain().resolve(close).source == .cache)
    }

    @Test func instrumentalRoundTripsThroughCache() async throws {
        http.set(path, .status(200, "INSTRUMENTAL"))
        let first = try await chain().resolve(query)
        guard case let .found(result) = first.outcome else { Issue.record("enstrümantal bulunamadı"); return }
        #expect(result.isInstrumental && first.cached)
        let second = try await chain().resolve(query)
        #expect(second.source == .cache && second.outcome.result?.isInstrumental == true)
    }

    @Test func cancellationStopsWithoutCaching() async throws {
        http.set(path, .wait(.seconds(5)))
        let chain = chain()
        let task = Task { try await chain.resolve(query) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await database.cachedLyrics(trackID: query.trackID) == nil)
    }

    @Test func providersRunInPriorityOrder() {
        let c = chain()
        #expect(c.providers.map(\.id) == [.local, .lrclib])
    }

    @Test func migrationAddsDurationColumn() async throws {
        #expect(try await database.appliedMigrations() == ["v1", "v2"])
    }
}
