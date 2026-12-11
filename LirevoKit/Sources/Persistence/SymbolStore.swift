// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// `symbol_cache` satırı (docs/backend_schema.md §2): kelime → simge eşlemesinin önbelleği. Yalnız gömme genişletmesi
/// sonuçları (eşleşme ve eşleşmeme) yazılır; tohum sözlük her seferinde bellekte aranır (sözlük güncellenince eski
/// kayıt onu gölgelemez).
public struct SymbolCacheRecord: Sendable, Equatable {
    public enum Source: String, Sendable {
        case seed, embedding, user
        /// Eşleşme yok (gömme denendi, eşik altı).
        case none
    }

    public var language: String
    /// Küçük harf yüzey biçim.
    public var word: String
    public var symbol: String?
    public var emoji: String?
    public var source: Source
    public var score: Double?

    public init(language: String, word: String, symbol: String?, emoji: String?, source: Source, score: Double?) {
        self.language = language
        self.word = word
        self.symbol = symbol
        self.emoji = emoji
        self.source = source
        self.score = score
    }
}

extension AppDatabase {
    public func cachedSymbol(language: String, word: String) async throws -> SymbolCacheRecord? {
        try await read { (db: Database) throws -> SymbolCacheRecord? in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM symbol_cache WHERE lang = ? AND word = ?",
                                             arguments: [language, word]) else { return nil }
            return SymbolCacheRecord(language: row["lang"], word: row["word"], symbol: row["symbol"], emoji: row["emoji"],
                                     source: SymbolCacheRecord.Source(rawValue: row["source"]) ?? .none, score: row["score"])
        }
    }

    public func storeSymbol(_ record: SymbolCacheRecord) async throws {
        try await write { (db: Database) throws -> Void in
            try db.execute(
                sql: """
                    INSERT INTO symbol_cache (lang, word, symbol, emoji, source, score) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT (lang, word) DO UPDATE SET symbol = excluded.symbol, emoji = excluded.emoji,
                        source = excluded.source, score = excluded.score
                    """,
                arguments: [record.language, record.word, record.symbol, record.emoji, record.source.rawValue, record.score])
        }
    }
}
