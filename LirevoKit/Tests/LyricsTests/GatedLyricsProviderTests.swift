// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Persistence
import Testing
@testable import Lyrics

/// M8-T3: uzaktan kapatılan kaynak istek yapmaz ve şarkıyı "sözü yok" diye önbelleğe yazdırmaz.
struct GatedLyricsProviderTests {
    struct Never: LyricsProvider {
        let id = ProviderID(rawValue: "t")
        let priority = 1
        func fetch(_ query: TrackQuery) async throws -> LyricsResult? { nil }
    }

    @Test func disabledProviderIsAFailureNotAMiss() async throws {
        let flags = LiveFlags(FeatureFlags(enabled: []))
        let chain = LyricsChain(providers: [GatedLyricsProvider(Never()) { flags[.lrclibProvider] }],
                                cache: CacheProvider(database: AppDatabase.inMemory()))
        let query = TrackQuery(title: "a", artist: "b", album: nil, duration: 100, source: "spotify")
        let off = try await chain.resolve(query)
        #expect(off.failures.count == 1 && !off.cached)
        flags.set(FeatureFlags(enabled: [.lrclibProvider]))
        let on = try await chain.resolve(query)
        #expect(on.failures.isEmpty && on.cached)
    }
}
