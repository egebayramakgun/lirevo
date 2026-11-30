// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Testing
@testable import Lyrics

/// İstek → yanıt yönlendirici; istekler kaydedilir.
final class Router: Sendable {
    typealias Handler = @Sendable (URLComponents) -> (Int, String)
    private let state = OSAllocatedUnfairLock(initialState: (handler: Optional<Handler>.none, requests: [URLComponents]()))

    func on(_ handler: @escaping Handler) { state.withLock { $0.handler = handler } }
    var requests: [URLComponents] { state.withLock { $0.requests } }
    func param(_ c: URLComponents, _ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }

    var fetch: HTTPFetch {
        { [self] request in
            let c = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let handler = state.withLock { s -> Handler? in s.requests.append(c); return s.handler }
            let (status, body) = handler?(c) ?? (404, "")
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private func json(_ object: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func record(id: Int = 1, track: String, artist: String, duration: Double = 182, synced: String? = "[00:05.00]line one\n[00:09.00]line two",
                    plain: String? = "line one\nline two", instrumental: Bool = false, lyricsfile: String? = nil, wordSync: Bool = false) -> [String: Any] {
    var r: [String: Any] = ["id": id, "trackName": track, "artistName": artist, "albumName": "Fixtures", "duration": duration,
                            "instrumental": instrumental, "hasWordSync": wordSync]
    r["syncedLyrics"] = synced ?? NSNull()
    r["plainLyrics"] = plain ?? NSNull()
    r["lyricsfile"] = lyricsfile ?? NSNull()
    return r
}

@Suite struct LRCLIBProviderTests {
    let router = Router()
    let query = TrackQuery(title: "Copper Morning - Remastered 2011", artist: "Lirevo Test Ensemble feat. Guest", album: "Fixtures",
                           duration: 182, source: "spotify")

    func provider(degraded: TimeInterval = 600, now: @escaping @Sendable () -> Date = Date.init) -> LRCLIBProvider {
        LRCLIBProvider(fetch: router.fetch, degradedDuration: degraded, retryDelay: .zero, now: now)
    }

    @Test func rawGetHitUsesAllParameters() async throws {
        router.on { c in c.path == "/api/get" ? (200, json(record(track: "Copper Morning - Remastered 2011", artist: "Lirevo Test Ensemble"))) : (404, "") }
        let lookup = try await provider().lookup(query)
        #expect(lookup.step == .getRaw && lookup.result?.parsed.format == .lrc && lookup.result?.providerRef == "1")
        let first = try #require(router.requests.first)
        #expect(first.host == "lrclib.net" && first.scheme == "https")
        #expect(router.param(first, "artist_name") == "Lirevo Test Ensemble feat. Guest")
        #expect(router.param(first, "track_name") == "Copper Morning - Remastered 2011")
        #expect(router.param(first, "album_name") == "Fixtures" && router.param(first, "duration") == "182")
        #expect(router.requests.count == 1)
    }

    @Test func normalizedGetWhenRawMisses() async throws {
        router.on { [router] c in
            guard c.path == "/api/get", router.param(c, "track_name") == "Copper Morning" else { return (404, "") }
            #expect(router.param(c, "artist_name") == "Lirevo Test Ensemble")
            return (200, json(record(track: "Copper Morning", artist: "Lirevo Test Ensemble")))
        }
        let lookup = try await provider().lookup(query)
        #expect(lookup.step == .getNormalized)
        #expect(router.requests.map(\.path) == ["/api/get", "/api/get"])
    }

    @Test func normalizedGetSkippedWhenNamesUnchanged() async throws {
        let plain = TrackQuery(title: "Copper Morning", artist: "Lirevo Test Ensemble", duration: 182, source: "music")
        _ = try await provider().lookup(plain)
        #expect(router.requests.map(\.path) == ["/api/get", "/api/search"])
    }

    @Test func searchScoringPicksBestAboveThresholdAndDropsWrongDuration() async throws {
        router.on { c in
            guard c.path == "/api/search" else { return (404, "") }
            return (200, json([
                record(id: 10, track: "Copper Morning (Live)", artist: "Lirevo Test Ensemble", duration: 260),   // süre dışı
                record(id: 11, track: "Copper Mourning", artist: "Someone Else", duration: 182),                 // düşük puan
                record(id: 12, track: "Copper Morning", artist: "Lirevo Test Ensemble", duration: 183),
            ]))
        }
        let lookup = try await provider().lookup(query)
        #expect(lookup.step == .search && lookup.result?.providerRef == "12")
        #expect(lookup.searchCandidates == 2 && (lookup.score ?? 0) >= 0.95)
    }

    @Test func searchRejectsEverythingBelowThreshold() async throws {
        router.on { c in
            c.path == "/api/search" ? (200, json([record(track: "Completely Different", artist: "Nobody", duration: 182)])) : (404, "")
        }
        let lookup = try await provider().lookup(query)
        #expect(lookup.result == nil && lookup.searchCandidates == 1)
    }

    @Test func alternateSpellingsScoreThroughVariants() {
        let q = TrackQuery(title: "Through the Night", artist: "IU", duration: 254, source: "music")
        let r = LRCLIBProvider.Record(trackName: "Through the Night (밤편지)", artistName: "IU (아이유)", duration: 254)
        #expect(LRCLIBProvider.score(r, query: q) >= 0.99)
        let hangul = TrackQuery(title: "밤편지", artist: "아이유", duration: 254, source: "spotify")
        #expect(LRCLIBProvider.score(r, query: hangul) >= 0.99)
        let group = LRCLIBProvider.Record(trackName: "¡Corre!", artistName: "Jesse & Joy", duration: 200)
        #expect(LRCLIBProvider.score(group, query: TrackQuery(title: "¡Corre!", artist: "Jesse & Joy", duration: 201, source: "music")) >= 0.99)
    }

    @Test func plainOnlyGetContinuesToSearchForSynced() async throws {
        router.on { c in
            switch c.path {
            case "/api/get": return (200, json(record(id: 1, track: "Copper Morning", artist: "Lirevo Test Ensemble", synced: nil)))
            case "/api/search": return (200, json([record(id: 2, track: "Copper Morning", artist: "Lirevo Test Ensemble")]))
            default: return (404, "")
            }
        }
        let lookup = try await provider().lookup(query)
        #expect(lookup.step == .search && lookup.result?.providerRef == "2" && lookup.result?.parsed.isSynced == true)
    }

    @Test func plainOnlyEverywhereReturnsUnsyncedFallback() async throws {
        router.on { c in
            c.path == "/api/get" ? (200, json(record(id: 7, track: "Copper Morning", artist: "Lirevo Test Ensemble", synced: nil))) : (200, "[]")
        }
        let lookup = try await provider().lookup(query)
        let result = try #require(lookup.result)
        #expect(!result.isUsable && result.parsed.format == .plain && lookup.step == .getRaw)
    }

    @Test func instrumentalAndWordSync() async throws {
        router.on { _ in (200, json(record(track: "Copper Morning", artist: "Lirevo Test Ensemble", synced: nil, plain: nil, instrumental: true))) }
        let instrumental = try #require(try await provider().fetch(query))
        #expect(instrumental.isInstrumental && instrumental.isUsable)

        let file = """
        version: '1.0'
        metadata:
          title: Copper Morning
          language: en
        lines:
        - text: Copper morning
          start_ms: 5000
          end_ms: 8000
          words:
          - text: 'Copper '
            start_ms: 5000
          - text: morning
            start_ms: 5600
        """
        router.on { _ in (200, json(record(track: "Copper Morning", artist: "Lirevo Test Ensemble", lyricsfile: file, wordSync: true))) }
        let words = try #require(try await provider().fetch(query))
        #expect(words.parsed.format == .lyricsfile && words.parsed.hasWordTiming && words.language == "en")
        // lyricsfile bozuksa syncedLyrics'e düşülür.
        router.on { _ in (200, json(record(track: "Copper Morning", artist: "Lirevo Test Ensemble", lyricsfile: "lines: [", wordSync: true))) }
        #expect(try await provider().fetch(query)?.parsed.format == .lrc)
    }

    @Test func rateLimitDegradesForTenMinutesWithoutRequests() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
        let p = provider(now: { clock.withLock { $0 } })
        router.on { _ in (429, "") }
        await #expect(throws: LyricsProviderError.rateLimited) { try await p.fetch(query) }
        #expect(await p.health == .degraded(reason: "rateLimited"))
        let sent = router.requests.count
        clock.withLock { $0 = $0.addingTimeInterval(599) }
        await #expect(throws: LyricsProviderError.rateLimited) { try await p.fetch(query) }
        #expect(router.requests.count == sent)                         // kısıtlıyken istek yok
        clock.withLock { $0 = $0.addingTimeInterval(2) }
        router.on { _ in (404, "") }
        #expect(try await p.fetch(query) == nil)
        #expect(await p.health == .ok)
        #expect(await p.healthReporter.health == .ok && p.healthReporter.id == .lrclib)
    }

    @Test func serverErrorRetriesOnceThenDegrades() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        router.on { _ in calls.withLock { $0 += 1 }; return (503, "") }
        let p = provider()
        await #expect(throws: LyricsProviderError.server(503)) { try await p.fetch(query) }
        #expect(calls.withLock { $0 } == 2)
        #expect(await p.health == .degraded(reason: "server"))
        // Tek seferlik 5xx: yeniden deneme kurtarır, kısıtlanmaz.
        let flaky = OSAllocatedUnfairLock(initialState: 0)
        router.on { c in
            let n = flaky.withLock { $0 += 1; return $0 }
            return n == 1 ? (502, "") : (c.path == "/api/get" ? (200, json(record(track: "Copper Morning", artist: "Lirevo Test Ensemble"))) : (404, ""))
        }
        let p2 = provider()
        #expect(try await p2.fetch(query) != nil)
        #expect(await p2.health == .ok)
    }

    @Test func networkErrorsAreClassified() async throws {
        let p = LRCLIBProvider(fetch: { _ in throw URLError(.notConnectedToInternet) }, retryDelay: .zero)
        await #expect(throws: LyricsProviderError.network) { try await p.fetch(query) }
        #expect(await p.health == .ok)                                  // ağ yokluğu sağlayıcıyı kısıtlamaz
        let timeouts = OSAllocatedUnfairLock(initialState: 0)
        let slow = LRCLIBProvider(fetch: { _ in timeouts.withLock { $0 += 1 }; throw URLError(.timedOut) }, retryDelay: .zero)
        await #expect(throws: LyricsProviderError.network) { try await slow.fetch(query) }
        #expect(timeouts.withLock { $0 } == 2)                         // bir yeniden deneme
    }

    @Test func malformedJSONIsAServerError() async throws {
        router.on { _ in (200, "{not json") }
        await #expect(throws: LyricsProviderError.server(200)) { try await provider().fetch(query) }
    }

    @Test func plusSignIsPercentEncoded() {
        let url = LRCLIBProvider.url(URL(string: "https://lrclib.net/api/get")!, [URLQueryItem(name: "artist_name", value: "Florence + The Machine")])
        #expect(url.absoluteString == "https://lrclib.net/api/get?artist_name=Florence%20%2B%20The%20Machine")
    }

    @Test func similarityAndDurationScore() {
        #expect(LRCLIBProvider.similarity("Hello", "hello!") == 1)
        #expect(LRCLIBProvider.similarity("", "x") == 0)
        #expect(abs(LRCLIBProvider.similarity("abcd", "abce") - 0.75) < 1e-9)
        #expect(LRCLIBProvider.durationScore(nil) == 0.5 && LRCLIBProvider.durationScore(-1.5) == 1)
        #expect(LRCLIBProvider.durationScore(6) == 0.5 && LRCLIBProvider.durationScore(12) == 0)
    }
}
