// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// Test verisi. Metinler uydurma yer tutuculardır (gerçek şarkı sözü yok).
enum Fixture {
    static let day: Int64 = 24 * 60 * 60

    static func insertTrack(_ db: Database, id: String, lastPlayedAt: Int64) throws {
        try db.execute(
            sql: """
                INSERT INTO track (id, source, source_track_id, title, artist, album, duration_ms,
                                   norm_title, norm_artist, first_seen_at, last_played_at)
                VALUES (?, 'spotify', ?, 'Title', 'Artist', NULL, 200000, 'title', 'artist', ?, ?)
                """,
            arguments: [id, "spotify:track:\(id)", lastPlayedAt, lastPlayedAt]
        )
    }

    /// Bir söz belgesi, iki satır ve her satırda iki kelime ekler.
    static func insertLyrics(_ db: Database, trackID: String, fetchedAt: Int64, expiresAt: Int64) throws {
        try db.execute(
            sql: """
                INSERT INTO lyrics_document (track_id, status, provider, timing_quality, fetched_at, expires_at)
                VALUES (?, 'found', 'lrclib', 'estimated', ?, ?)
                """,
            arguments: [trackID, fetchedAt, expiresAt]
        )
        for line in 0..<2 {
            try db.execute(
                sql: "INSERT INTO lyric_line (track_id, idx, start_ms, end_ms, text) VALUES (?, ?, ?, ?, ?)",
                arguments: [trackID, line, line * 2000, line * 2000 + 1900, "placeholder line \(line)"]
            )
            for word in 0..<2 {
                try db.execute(
                    sql: """
                        INSERT INTO lyric_word (track_id, line_idx, idx, start_ms, end_ms, text, quality)
                        VALUES (?, ?, ?, ?, ?, ?, 'estimated')
                        """,
                    arguments: [trackID, line, word, line * 2000 + word * 900, line * 2000 + word * 900 + 800, "w\(word)"]
                )
            }
        }
    }

    static func insertOffset(_ db: Database, trackID: String, offsetMs: Int, updatedAt: Int64) throws {
        try db.execute(
            sql: "INSERT INTO track_offset (track_id, offset_ms, updated_at) VALUES (?, ?, ?)",
            arguments: [trackID, offsetMs, updatedAt]
        )
    }

    static func count(_ db: Database, _ table: String, where condition: String = "1") throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE \(condition)") ?? 0
    }
}

/// Her test için benzersiz geçici klasör.
func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "LirevoPersistenceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
