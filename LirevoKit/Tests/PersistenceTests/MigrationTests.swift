// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite struct MigrationTests {
    /// docs/backend_schema.md §2 ile birebir (tüm migration'lar uygulandıktan sonra).
    private let expectedColumns: [String: [String]] = [
        "track": ["id", "source", "source_track_id", "title", "artist", "album", "duration_ms",
                  "norm_title", "norm_artist", "first_seen_at", "last_played_at"],
        "lyrics_document": ["track_id", "status", "provider", "provider_ref", "language", "timing_quality",
                            "is_instrumental", "raw_format", "raw_payload", "fetched_at", "expires_at",
                            "duration_ms"],                                   // v2
        "lyric_line": ["track_id", "idx", "start_ms", "end_ms", "text", "translation", "translation_lang", "romanized"],
        "lyric_word": ["track_id", "line_idx", "idx", "start_ms", "end_ms", "text", "quality"],
        "track_offset": ["track_id", "offset_ms", "updated_at"],
        "palette_cache": ["artwork_key", "primary_oklab", "highlight_oklab", "secondary_oklab", "is_monochrome", "created_at"],
        "symbol_cache": ["lang", "word", "symbol", "emoji", "source", "score"],
        "lockscreen_probe": ["os_build", "result", "detail", "probed_at"],
        "clip_export": ["id", "track_id", "file_path", "duration_s", "layout", "include_audio", "created_at"],
    ]

    private func migratedQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try Migrations.migrator.migrate(queue)
        return queue
    }

    @Test func migrationsCreateTheDocumentedTables() throws {
        let queue = try migratedQueue()
        try queue.read { (db: Database) throws -> Void in
            for (table, columns) in expectedColumns {
                #expect(try db.tableExists(table), "\(table) yok")
                #expect(try db.columns(in: table).map(\.name) == columns, "\(table) sütunları farklı")
            }
            let userTables = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%'
                """)
            #expect(Set(userTables) == Set(expectedColumns.keys))
        }
    }

    @Test func v1CreatesTheSourceIndex() throws {
        let queue = try migratedQueue()
        try queue.read { (db: Database) throws -> Void in
            let index = try db.indexes(on: "track").first { $0.name == "idx_track_source" }
            #expect(index?.columns == ["source", "source_track_id"])
        }
    }

    @Test func primaryKeys() throws {
        let queue = try migratedQueue()
        try queue.read { (db: Database) throws -> Void in
            #expect(try db.primaryKey("lyric_line").columns == ["track_id", "idx"])
            #expect(try db.primaryKey("lyric_word").columns == ["track_id", "line_idx", "idx"])
            #expect(try db.primaryKey("symbol_cache").columns == ["lang", "word"])
        }
    }

    @Test func migratingTwiceIsANoOp() throws {
        let queue = try migratedQueue()
        try queue.write { try Fixture.insertTrack($0, id: "a", lastPlayedAt: 1) }
        try Migrations.migrator.migrate(queue)
        try queue.read { (db: Database) throws -> Void in
            #expect(try Migrations.migrator.appliedIdentifiers(db) == Set(Migrations.identifiers))
            #expect(try Fixture.count(db, "track") == 1)
        }
    }

    @Test func offsetRangeIsEnforced() throws {
        let queue = try migratedQueue()
        try queue.write { (db: Database) throws -> Void in
            try Fixture.insertTrack(db, id: "a", lastPlayedAt: 1)
            try Fixture.insertOffset(db, trackID: "a", offsetMs: 2000, updatedAt: 1)
            try db.execute(sql: "DELETE FROM track_offset")
            #expect(throws: DatabaseError.self) {
                try Fixture.insertOffset(db, trackID: "a", offsetMs: 2001, updatedAt: 1)
            }
            #expect(throws: DatabaseError.self) {
                try Fixture.insertOffset(db, trackID: "a", offsetMs: -2001, updatedAt: 1)
            }
        }
    }

    @Test func foreignKeysAreEnforced() throws {
        let queue = try migratedQueue()
        try queue.write { (db: Database) throws -> Void in
            #expect(throws: DatabaseError.self) {
                try Fixture.insertLyrics(db, trackID: "missing", fetchedAt: 0, expiresAt: 1)
            }
        }
    }

    @Test func deletingATrackCascades() throws {
        let queue = try migratedQueue()
        try queue.write { (db: Database) throws -> Void in
            try Fixture.insertTrack(db, id: "a", lastPlayedAt: 1)
            try Fixture.insertLyrics(db, trackID: "a", fetchedAt: 0, expiresAt: 10)
            try Fixture.insertOffset(db, trackID: "a", offsetMs: 300, updatedAt: 1)
            try db.execute(sql: """
                INSERT INTO clip_export (id, track_id, file_path, duration_s, layout, include_audio, created_at)
                VALUES ('clip', 'a', '/tmp/x.mp4', 15, 'portrait_9_16', 0, 1)
                """)

            try db.execute(sql: "DELETE FROM track WHERE id = 'a'")

            #expect(try Fixture.count(db, "lyrics_document") == 0)
            #expect(try Fixture.count(db, "lyric_line") == 0)
            #expect(try Fixture.count(db, "lyric_word") == 0)
            #expect(try Fixture.count(db, "track_offset") == 0)
            #expect(try Fixture.count(db, "clip_export", where: "track_id IS NULL") == 1)
        }
    }
}
