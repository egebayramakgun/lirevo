// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import GRDB

/// `lyrics_document` satırı (docs/backend_schema.md §2). Ham söz sıkıştırılmış saklanır; ayrıştırma ve biçim
/// Lyrics modülündedir (Persistence üst modülleri bilmez).
public struct LyricsCacheRecord: Sendable, Equatable {
    public enum Status: String, Sendable {
        case found
        case notFound = "not_found"
        case unsyncedOnly = "unsynced_only"
    }

    public var trackID: String
    public var status: Status
    public var provider: String?
    public var providerRef: String?
    public var language: String?
    public var timingQuality: String?
    public var isInstrumental: Bool
    public var rawFormat: String?
    public var rawPayload: String?
    /// Sözün ait olduğu kaydın süresi (ms); bilinmiyorsa `nil`.
    public var durationMs: Int?
    public var fetchedAt: Date
    public var expiresAt: Date

    public init(trackID: String, status: Status, provider: String? = nil, providerRef: String? = nil, language: String? = nil,
                timingQuality: String? = nil, isInstrumental: Bool = false, rawFormat: String? = nil, rawPayload: String? = nil,
                durationMs: Int? = nil, fetchedAt: Date, expiresAt: Date) {
        self.trackID = trackID
        self.status = status
        self.provider = provider
        self.providerRef = providerRef
        self.language = language
        self.timingQuality = timingQuality
        self.isInstrumental = isInstrumental
        self.rawFormat = rawFormat
        self.rawPayload = rawPayload
        self.durationMs = durationMs
        self.fetchedAt = fetchedAt
        self.expiresAt = expiresAt
    }
}

extension AppDatabase {
    public func cachedLyrics(trackID: String) async throws -> LyricsCacheRecord? {
        try await read { (db: Database) throws -> LyricsCacheRecord? in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM lyrics_document WHERE track_id = ?", arguments: [trackID]),
                  let status = LyricsCacheRecord.Status(rawValue: row["status"]) else { return nil }
            let payload = (row["raw_payload"] as Data?).flatMap(Self.decompress)
            return LyricsCacheRecord(
                trackID: row["track_id"], status: status, provider: row["provider"], providerRef: row["provider_ref"],
                language: row["language"], timingQuality: row["timing_quality"], isInstrumental: row["is_instrumental"],
                rawFormat: row["raw_format"], rawPayload: payload, durationMs: row["duration_ms"],
                fetchedAt: Date(timeIntervalSince1970: TimeInterval(row["fetched_at"] as Int64)),
                expiresAt: Date(timeIntervalSince1970: TimeInterval(row["expires_at"] as Int64)))
        }
    }

    /// Kaydı yazar (varsa değiştirir; eski satır/kelime kayıtları cascade ile silinir). Parça `track` tablosunda yoksa
    /// `track` ile eklenir (`last_played_at` değişmez; çalma kaydı NowPlaying'dedir).
    public func storeLyrics(_ record: LyricsCacheRecord, track: TrackRecord, now: Date = Date()) async throws {
        let seconds = Int64(now.timeIntervalSince1970)
        let payload = record.rawPayload.flatMap { Self.compress($0) }
        try await write { (db: Database) throws -> Void in
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO track (id, source, source_track_id, title, artist, album, duration_ms,
                                                 norm_title, norm_artist, first_seen_at, last_played_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    track.id, track.source, track.sourceTrackID, track.title, track.artist, track.album, track.durationMs,
                    TrackIdentity.normalizedTitle(track.title), TrackIdentity.normalizedArtist(track.artist), seconds, seconds,
                ])
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO lyrics_document (track_id, status, provider, provider_ref, language, timing_quality,
                        is_instrumental, raw_format, raw_payload, fetched_at, expires_at, duration_ms)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    record.trackID, record.status.rawValue, record.provider, record.providerRef, record.language,
                    record.timingQuality, record.isInstrumental, record.rawFormat, payload,
                    Int64(record.fetchedAt.timeIntervalSince1970), Int64(record.expiresAt.timeIntervalSince1970), record.durationMs,
                ])
        }
    }

    public func deleteLyrics(trackID: String) async throws {
        try await write { (db: Database) throws -> Void in
            try db.execute(sql: "DELETE FROM lyrics_document WHERE track_id = ?", arguments: [trackID])
        }
    }

    static func compress(_ text: String) -> Data? {
        try? (Data(text.utf8) as NSData).compressed(using: .zlib) as Data
    }

    static func decompress(_ data: Data) -> String? {
        guard let raw = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
        return String(data: raw, encoding: .utf8)
    }
}
