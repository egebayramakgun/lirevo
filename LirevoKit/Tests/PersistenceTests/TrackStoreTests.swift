// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite struct TrackStoreTests {
    private let record = TrackRecord(
        id: "abc", source: "spotify", sourceTrackID: "spotify:track:1", title: "Şarkı - Remastered 2011",
        artist: "Grup & Konuk", album: "Albüm", durationMs: 200_000)

    @Test func recordTrackInsertsThenUpdatesLastPlayed() async throws {
        let database = AppDatabase.inMemory()
        try await database.recordTrackPlayed(record, now: Date(timeIntervalSince1970: 1000))
        var updated = record
        updated.source = "music"
        updated.durationMs = 201_000
        try await database.recordTrackPlayed(updated, now: Date(timeIntervalSince1970: 5000))

        try await database.read { (db: Database) throws -> Void in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT * FROM track WHERE id = 'abc'"))
            #expect(row["first_seen_at"] as Int64 == 1000)
            #expect(row["last_played_at"] as Int64 == 5000)
            #expect(row["source"] as String == "music")
            #expect(row["duration_ms"] as Int == 201_000)
            #expect(row["norm_title"] as String == "sarkı".folding(options: .diacriticInsensitive, locale: nil))
            #expect(row["norm_artist"] as String == "grup")
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM track") == 1)
        }
    }

    @Test func offsetRoundTripsClampsAndClears() async throws {
        let database = AppDatabase.inMemory()
        try await database.recordTrackPlayed(record)
        #expect(try await database.trackOffset(trackID: "abc") == nil)

        #expect(try await database.setTrackOffset(-300, trackID: "abc") == -300)
        #expect(try await database.trackOffset(trackID: "abc") == -300)
        #expect(try await database.setTrackOffset(9999, trackID: "abc") == 2000)
        #expect(try await database.trackOffset(trackID: "abc") == 2000)
        #expect(try await database.setTrackOffset(0, trackID: "abc") == 0)
        #expect(try await database.trackOffset(trackID: "abc") == nil)
    }

    @Test func offsetForUnknownTrackFails() async {
        let database = AppDatabase.inMemory()
        await #expect(throws: (any Error).self) { try await database.setTrackOffset(100, trackID: "missing") }
    }

    @Test func offsetSurvivesTrackUpdate() async throws {
        let database = AppDatabase.inMemory()
        try await database.recordTrackPlayed(record)
        try await database.setTrackOffset(150, trackID: "abc")
        try await database.recordTrackPlayed(record, now: Date(timeIntervalSince1970: 9000))
        #expect(try await database.trackOffset(trackID: "abc") == 150)
    }
}
