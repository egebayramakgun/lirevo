// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Testing
@testable import Lyrics

/// Parça adına göre yanıt veren sahte sağlayıcı; isteğe bağlı gecikme.
struct ScriptedProvider: LyricsProvider {
    let id = ProviderID.lrclib
    let priority = 10
    let replies: [String: Result<String?, LyricsProviderError>]
    var delay: Duration = .zero
    let calls = OSAllocatedUnfairLock(initialState: [String]())

    func fetch(_ query: TrackQuery) async throws -> LyricsResult? {
        calls.withLock { $0.append(query.title) }
        if delay > .zero { try await Task.sleep(for: delay) }
        switch replies[query.title] ?? .success(nil) {
        case let .success(raw?): return LyricsResult(provider: id, raw: raw, parsed: try LyricsParser.parse(raw), language: "en")
        case .success(nil): return nil
        case let .failure(error): throw error
        }
    }
}

@Suite struct LyricsServiceTests {
    static let synced = "[00:01.00]first line\n[00:04.00]second line\n"

    func service(_ provider: ScriptedProvider, bus: EventBus) -> LyricsService {
        LyricsService(chain: LyricsChain(providers: [provider], cache: nil), eventBus: bus)
    }

    func q(_ title: String) -> TrackQuery { TrackQuery(title: title, artist: "Lirevo Test Ensemble", duration: 180, source: "music") }

    @Test func publishesReadyDocumentAndStatus() async throws {
        let bus = EventBus()
        let ready = bus.subscribe(to: LyricsReady.self)
        let s = service(ScriptedProvider(replies: ["A": .success(Self.synced)]), bus: bus)
        await s.update(q("A"))
        await s.waitForIdle()
        var it = ready.makeAsyncIterator()
        let doc = try #require(await it.next()?.document)
        #expect(doc.trackID == q("A").trackID && doc.lines.count == 2 && doc.quality == .estimated)
        #expect(s.status == LyricsStatus(trackID: q("A").trackID, kind: .found(provider: .lrclib, quality: .estimated)))
        #expect(await s.health == .ok)
    }

    @Test func unavailableReasons() async throws {
        let bus = EventBus()
        let events = bus.subscribe(to: LyricsUnavailable.self)
        let s = service(ScriptedProvider(replies: ["plain": .success("no timing\nat all"), "offline": .failure(.network)]), bus: bus)
        var it = events.makeAsyncIterator()
        await s.update(q("missing")); await s.waitForIdle()
        #expect(await it.next()?.reason == .notFound)
        await s.update(q("plain")); await s.waitForIdle()
        let unsynced = await it.next()
        #expect(unsynced?.reason == .unsyncedOnly)
        // Yavaş kayan belge olayla gelir (kullanıcı isterse gösterilir), parça süresine yayılmış.
        #expect(unsynced?.unsynced?.lines.map(\.text) == ["no timing", "at all"])
        #expect((unsynced?.unsynced?.lines.last?.end ?? 0) <= 180)
        await s.update(q("offline")); await s.waitForIdle()
        #expect(await it.next()?.reason == .unreachable)
        #expect(await s.health == .degraded(reason: "unreachable"))
        #expect(s.status.kind == .unavailable(.unreachable))
    }

    @Test func newTrackCancelsPreviousSearch() async throws {
        let bus = EventBus()
        let ready = bus.subscribe(to: LyricsReady.self)
        let provider = ScriptedProvider(replies: ["slow": .success(Self.synced), "fast": .success(Self.synced)], delay: .milliseconds(300))
        let s = service(provider, bus: bus)
        await s.update(q("slow"))
        try await Task.sleep(for: .milliseconds(50))
        await s.update(q("fast"))
        await s.waitForIdle()
        try await Task.sleep(for: .milliseconds(400))                     // iptal edilen arama hiçbir şey yayınlamamalı
        var it = ready.makeAsyncIterator()
        #expect(await it.next()?.document.trackID == q("fast").trackID)
        let leftover = Task { await it.next() }
        try await Task.sleep(for: .milliseconds(100))
        leftover.cancel()
        #expect(await leftover.value == nil)
    }

    @Test func sameTrackIsNotSearchedTwiceButRefreshForces() async throws {
        let provider = ScriptedProvider(replies: ["A": .success(Self.synced)])
        let s = service(provider, bus: EventBus())
        await s.update(q("A")); await s.waitForIdle()
        await s.update(q("A")); await s.waitForIdle()
        #expect(provider.calls.withLock { $0 } == ["A"])
        await s.refresh(q("A")); await s.waitForIdle()
        #expect(provider.calls.withLock { $0 } == ["A", "A"])
        await s.update(nil)
        #expect(s.status == LyricsStatus(trackID: nil, kind: .idle))
    }
}
