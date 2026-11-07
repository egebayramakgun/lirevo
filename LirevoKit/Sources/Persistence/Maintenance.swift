// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// Bir bakım çalıştırmasının sonucu.
public struct MaintenanceReport: Sendable, Equatable {
    /// Süresi dolduğu için silinen `lyrics_document` sayısı (satırlar ve kelimeler cascade ile gider).
    public var expiredLyricsDocuments: Int
    /// Uzun süredir çalınmadığı için silinen `track` sayısı.
    public var staleTracks: Int

    public init(expiredLyricsDocuments: Int, staleTracks: Int) {
        self.expiredLyricsDocuments = expiredLyricsDocuments
        self.staleTracks = staleTracks
    }
}

/// Bakım işi (docs/backend_schema.md §2): açılışta ve 24 saatte bir.
public enum Maintenance {
    /// Bu süredir çalınmamış parçalar silinir (offset'i olanlar hariç).
    public static let staleTrackAge: TimeInterval = 180 * 24 * 60 * 60

    /// Silme adımlarını tek işlemde çalıştırır. `PRAGMA optimize` işlem dışında ayrıca çalıştırılır.
    public static func run(_ db: Database, now: Date) throws -> MaintenanceReport {
        let nowSeconds = Int64(now.timeIntervalSince1970)

        try db.execute(sql: "DELETE FROM lyrics_document WHERE expires_at < ?", arguments: [nowSeconds])
        let expired = db.changesCount

        let cutoff = Int64(now.addingTimeInterval(-staleTrackAge).timeIntervalSince1970)
        try db.execute(
            sql: """
                DELETE FROM track
                WHERE last_played_at < ?
                  AND id NOT IN (SELECT track_id FROM track_offset)
                """,
            arguments: [cutoff]
        )
        let stale = db.changesCount

        return MaintenanceReport(expiredLyricsDocuments: expired, staleTracks: stale)
    }
}
