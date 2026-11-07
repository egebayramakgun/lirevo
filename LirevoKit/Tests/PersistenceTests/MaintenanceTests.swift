// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite struct MaintenanceTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private var nowSeconds: Int64 { Int64(now.timeIntervalSince1970) }

    @Test func removesExpiredLyricsWithLinesAndWords() async throws {
        let database = AppDatabase.inMemory()
        try await database.write { [nowSeconds] (db: Database) throws -> Void in
            try Fixture.insertTrack(db, id: "expired", lastPlayedAt: nowSeconds)
            try Fixture.insertTrack(db, id: "fresh", lastPlayedAt: nowSeconds)
            try Fixture.insertLyrics(db, trackID: "expired", fetchedAt: nowSeconds - 100 * Fixture.day, expiresAt: nowSeconds - 1)
            try Fixture.insertLyrics(db, trackID: "fresh", fetchedAt: nowSeconds, expiresAt: nowSeconds + 90 * Fixture.day)
        }

        let report = await database.runMaintenance(now: now)

        #expect(report == MaintenanceReport(expiredLyricsDocuments: 1, staleTracks: 0))
        try await database.read { (db: Database) throws -> Void in
            #expect(try Fixture.count(db, "lyrics_document") == 1)
            #expect(try Fixture.count(db, "lyric_line", where: "track_id = 'expired'") == 0)
            #expect(try Fixture.count(db, "lyric_word", where: "track_id = 'expired'") == 0)
            #expect(try Fixture.count(db, "lyric_word", where: "track_id = 'fresh'") == 4)
            #expect(try Fixture.count(db, "track") == 2)  // parçaların kendisi kalır
        }
    }

    @Test func removesStaleTracksButKeepsThoseWithOffsets() async throws {
        let database = AppDatabase.inMemory()
        let old = nowSeconds - 181 * Fixture.day
        try await database.write { [nowSeconds] (db: Database) throws -> Void in
            try Fixture.insertTrack(db, id: "stale", lastPlayedAt: old)
            try Fixture.insertTrack(db, id: "staleWithOffset", lastPlayedAt: old)
            try Fixture.insertOffset(db, trackID: "staleWithOffset", offsetMs: -250, updatedAt: old)
            try Fixture.insertTrack(db, id: "recent", lastPlayedAt: nowSeconds - 179 * Fixture.day)
        }

        let report = await database.runMaintenance(now: now)

        #expect(report?.staleTracks == 1)
        let remaining = try await database.read { try String.fetchAll($0, sql: "SELECT id FROM track ORDER BY id") }
        #expect(remaining == ["recent", "staleWithOffset"])
        #expect(try await database.read { try Fixture.count($0, "track_offset") } == 1)
    }

    @Test func isIdempotent() async throws {
        let database = AppDatabase.inMemory()
        try await database.write { [nowSeconds] (db: Database) throws -> Void in
            try Fixture.insertTrack(db, id: "stale", lastPlayedAt: nowSeconds - 200 * Fixture.day)
        }
        #expect(await database.runMaintenance(now: now)?.staleTracks == 1)
        #expect(await database.runMaintenance(now: now) == MaintenanceReport(expiredLyricsDocuments: 0, staleTracks: 0))
        #expect(await database.health == .ok)
    }

    @Test func leavesUnrelatedCachesAlone() async throws {
        let database = AppDatabase.inMemory()
        try await database.write { (db: Database) throws -> Void in
            try db.execute(sql: """
                INSERT INTO palette_cache VALUES ('k', '0.5,0,0', '0.7,0.1,0', '0.4,0,0', 0, 1);
                INSERT INTO symbol_cache VALUES ('en', 'sun', 'sun.max', NULL, 'seed', 1.0);
                INSERT INTO lockscreen_probe VALUES ('25B78', 'ok', NULL, 1);
                """)
        }
        _ = await database.runMaintenance(now: now)
        try await database.read { (db: Database) throws -> Void in
            #expect(try Fixture.count(db, "palette_cache") == 1)
            #expect(try Fixture.count(db, "symbol_cache") == 1)
            #expect(try Fixture.count(db, "lockscreen_probe") == 1)
        }
    }

    @Test func scheduleRunsImmediately() async throws {
        let database = AppDatabase.inMemory()
        try await database.write { (db: Database) throws -> Void in
            try Fixture.insertTrack(db, id: "ancient", lastPlayedAt: 0)
        }
        await database.startMaintenanceSchedule(interval: .seconds(3600))
        defer { Task { await database.stopMaintenanceSchedule() } }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        var remaining = 1
        while clock.now < deadline {
            remaining = try await database.read { try Fixture.count($0, "track") }
            if remaining == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(remaining == 0)
    }
}
