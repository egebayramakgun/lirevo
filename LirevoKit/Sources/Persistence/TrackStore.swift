// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import GRDB

/// `track` tablosu satırı (docs/backend_schema.md §2). Persistence üst modülleri bilmediği için
/// `NowPlaying.Track` yerine bu düz kayıt kullanılır; dönüşüm çağıran taraftadır.
public struct TrackRecord: Sendable, Equatable {
    public var id: String
    public var source: String
    public var sourceTrackID: String?
    public var title: String
    public var artist: String
    public var album: String?
    public var durationMs: Int

    public init(id: String, source: String, sourceTrackID: String?, title: String, artist: String, album: String?, durationMs: Int) {
        self.id = id
        self.source = source
        self.sourceTrackID = sourceTrackID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
    }
}

extension AppDatabase {
    public static let trackOffsetRangeMs = -2000...2000

    /// Parçayı kaydeder ya da günceller ve `last_played_at`'i yeniler. `first_seen_at` korunur.
    public func recordTrackPlayed(_ track: TrackRecord, now: Date = Date()) async throws {
        let seconds = Int64(now.timeIntervalSince1970)
        try await write { (db: Database) throws -> Void in
            try db.execute(
                sql: """
                    INSERT INTO track (id, source, source_track_id, title, artist, album, duration_ms,
                                       norm_title, norm_artist, first_seen_at, last_played_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        source = excluded.source, source_track_id = excluded.source_track_id,
                        title = excluded.title, artist = excluded.artist, album = excluded.album,
                        duration_ms = excluded.duration_ms, last_played_at = excluded.last_played_at
                    """,
                arguments: [
                    track.id, track.source, track.sourceTrackID, track.title, track.artist, track.album, track.durationMs,
                    TrackIdentity.normalizedTitle(track.title), TrackIdentity.normalizedArtist(track.artist), seconds, seconds,
                ])
        }
    }

    /// Kullanıcının parça için kaydettiği senkron düzeltmesi (ms); yoksa `nil`.
    public func trackOffset(trackID: String) async throws -> Int? {
        try await read { (db: Database) throws -> Int? in
            try Int.fetchOne(db, sql: "SELECT offset_ms FROM track_offset WHERE track_id = ?", arguments: [trackID])
        }
    }

    /// Düzeltmeyi kaydeder (±2000 ms'ye kırpılır); 0 kaydı siler. Parça `track` tablosunda olmalıdır
    /// (`recordTrackPlayed`). Kaydedilen değeri döndürür.
    @discardableResult
    public func setTrackOffset(_ offsetMs: Int, trackID: String, now: Date = Date()) async throws -> Int {
        let clamped = min(max(offsetMs, Self.trackOffsetRangeMs.lowerBound), Self.trackOffsetRangeMs.upperBound)
        let seconds = Int64(now.timeIntervalSince1970)
        try await write { (db: Database) throws -> Void in
            if clamped == 0 {
                try db.execute(sql: "DELETE FROM track_offset WHERE track_id = ?", arguments: [trackID])
            } else {
                try db.execute(
                    sql: """
                        INSERT INTO track_offset (track_id, offset_ms, updated_at) VALUES (?, ?, ?)
                        ON CONFLICT(track_id) DO UPDATE SET offset_ms = excluded.offset_ms, updated_at = excluded.updated_at
                        """,
                    arguments: [trackID, clamped, seconds])
            }
        }
        return clamped
    }
}
