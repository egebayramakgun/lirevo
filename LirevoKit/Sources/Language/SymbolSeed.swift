// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Kelime → simge tohum sözlüğü (M5-T13, docs/trd.md §4.9). Paketle gelen `symbol-seed.json` + kullanıcı eklemeleri
/// (`~/Library/Application Support/<ad>/symbols/seed.json`, aynı biçim; docs/backend_schema.md §1).
///
/// Biçim: `{"schema": 1, "concepts": [{"symbol": "heart.fill" | null, "emoji": "❤️", "en": [...], "tr": [...]}]}`.
/// Kelimeler küçük harf, kök/yalın hâl. Kullanıcı kaydı aynı kelime için paketle geleni geçersiz kılar.
public struct SymbolSeed: Sendable {
    public struct Concept: Sendable, Equatable, Decodable {
        public var symbol: String?
        public var emoji: String
        public var en: [String]
        public var tr: [String]

        public init(symbol: String?, emoji: String, en: [String] = [], tr: [String] = []) {
            self.symbol = symbol
            self.emoji = emoji
            self.en = en
            self.tr = tr
        }

        /// Kavramın kimliği (raporlarda): ilk İngilizce kelime, yoksa ilk Türkçe.
        public var key: String { en.first ?? tr.first ?? emoji }
    }

    public struct Entry: Sendable, Equatable {
        public var concept: Concept
        public var isUser: Bool
    }

    private struct File: Decodable {
        var schema: Int
        var concepts: [Concept]
    }

    /// Desteklenen biçim sürümü.
    public static let schemaVersion = 1

    /// Dil kodu ("en", "tr") → kelime → kayıt.
    public private(set) var entries: [String: [String: Entry]] = [:]
    public private(set) var concepts: [Concept] = []

    public init(concepts: [Concept], userConcepts: [Concept] = []) {
        for concept in concepts { add(concept, isUser: false) }
        for concept in userConcepts { add(concept, isUser: true) }
    }

    private mutating func add(_ concept: Concept, isUser: Bool) {
        concepts.append(concept)
        for (lang, words) in [("en", concept.en), ("tr", concept.tr)] {
            for word in words {
                let key = WordNormalizer.lowercased(word, language: lang)
                entries[lang, default: [:]][key] = Entry(concept: concept, isUser: isUser)
            }
        }
    }

    public func entry(_ word: String, language: String) -> Entry? {
        entries[language]?[word]
    }

    /// Bir dildeki tohum kelimeleri (gömme genişletmesi bunlara benzerliğe bakar).
    public func words(language: String) -> [String] {
        entries[language].map { Array($0.keys) } ?? []
    }

    public var wordCount: Int { entries.values.reduce(0) { $0 + $1.count } }

    public static func decode(_ data: Data) throws -> [Concept] {
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.schema <= schemaVersion else { throw CocoaError(.coderInvalidValue) }
        return file.concepts
    }

    /// Paketle gelen sözlük.
    public static func bundled() throws -> [Concept] {
        guard let url = Bundle.module.url(forResource: "symbol-seed", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try decode(Data(contentsOf: url))
    }
}
