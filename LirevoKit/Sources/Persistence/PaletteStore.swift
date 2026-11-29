// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// `palette_cache` satırı (docs/backend_schema.md §2). Renkler "L,a,b" metni; dönüşüm Palette modülündedir.
public struct PaletteCacheRecord: Sendable, Equatable {
    public var artworkKey: String
    public var primary: String
    public var highlight: String
    public var secondary: String
    public var isMonochrome: Bool

    public init(artworkKey: String, primary: String, highlight: String, secondary: String, isMonochrome: Bool) {
        self.artworkKey = artworkKey
        self.primary = primary
        self.highlight = highlight
        self.secondary = secondary
        self.isMonochrome = isMonochrome
    }
}

extension AppDatabase {
    public func cachedPalette(artworkKey: String) async throws -> PaletteCacheRecord? {
        try await read { (db: Database) throws -> PaletteCacheRecord? in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT * FROM palette_cache WHERE artwork_key = ?", arguments: [artworkKey]) else { return nil }
            return PaletteCacheRecord(
                artworkKey: row["artwork_key"], primary: row["primary_oklab"], highlight: row["highlight_oklab"],
                secondary: row["secondary_oklab"], isMonochrome: row["is_monochrome"])
        }
    }

    public func storePalette(_ record: PaletteCacheRecord, now: Date = Date()) async throws {
        let seconds = Int64(now.timeIntervalSince1970)
        try await write { (db: Database) throws -> Void in
            try db.execute(
                sql: """
                    INSERT INTO palette_cache (artwork_key, primary_oklab, highlight_oklab, secondary_oklab, is_monochrome, created_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(artwork_key) DO UPDATE SET
                        primary_oklab = excluded.primary_oklab, highlight_oklab = excluded.highlight_oklab,
                        secondary_oklab = excluded.secondary_oklab, is_monochrome = excluded.is_monochrome,
                        created_at = excluded.created_at
                    """,
                arguments: [record.artworkKey, record.primary, record.highlight, record.secondary, record.isMonochrome, seconds])
        }
    }
}
