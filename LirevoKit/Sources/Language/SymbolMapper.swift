// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation
import Lyrics
import NaturalLanguage
import os
import Persistence

public extension SubsystemID {
    static let symbols = SubsystemID("language.symbols")
}

/// Bir kelimenin simgesi.
public struct SymbolMatch: Sendable, Equatable {
    public enum Source: String, Sendable {
        /// Paketle gelen tohum sözlük.
        case seed
        /// Kullanıcının `symbols/seed.json` eklemesi.
        case user
        /// Gömme benzerliğiyle en yakın tohum kelime.
        case embedding
    }

    /// SF Symbol adı (bu sistemde doğrulanmış); yoksa `nil` ve `emoji` kullanılır.
    public var symbol: String?
    public var emoji: String
    public var source: Source
    /// Gömme benzerliği (tohumda 1).
    public var score: Double
    /// Kavramın kimliği (rapor için; tohum kelimesi, söz metni değil).
    public var concept: String

    public init(symbol: String?, emoji: String, source: Source, score: Double, concept: String) {
        self.symbol = symbol
        self.emoji = emoji
        self.source = source
        self.score = score
        self.concept = concept
    }
}

/// Kelime → SF Symbol/emoji eşleyicisi (M5-T13, docs/trd.md §4.9).
///
/// 1. Tohum sözlük (paketle gelen + kullanıcı eklemeleri), kelimenin kök adaylarıyla (`WordNormalizer`).
/// 2. `symbolMapperML` açıksa genişletme: `NLEmbedding.wordEmbedding` ile tohum kelimelere kosinüs benzerliği > 0,66
///    olan en yakın kavram. Yalnız gömmesi olan dillerde (macOS'ta İngilizce; Türkçe gömme yok), en az 4 harfli ve
///    yaygın işlev kelimesi olmayan kelimelerde.
/// 3. SF Symbol adı `NSImage(systemSymbolName:)` ile doğrulanır; bu sistemde yoksa yalnız emoji.
/// 4. Gömme sonuçları (eşleşmeme dahil) `symbol_cache`'e yazılır ve bellekte tutulur.
///
/// Yalnız "en" ve "tr" eşlenir; diğer dillerde simge yok. Sağlık: tohum yüklenemezse `unavailable`, diğer
/// durumlarda `ok` (önbellek yazılamaması eşlemeyi durdurmaz).
public actor SymbolMapper: HealthReporting {
    public nonisolated let id = SubsystemID.symbols

    /// trd §4.9'daki 0,62'den yükseltildi (M5-T13 ölçümü): 0,62–0,64 aralığı anlamsız eşleşmelerle doluydu
    /// (hell→wait, crazy→talk, sweet→birthday); iyi eşleşmeler daha yüksekte (champagne→wine 0,78, drums→guitar 0,72).
    /// Yanlış simge simgesizlikten kötüdür.
    public static let similarityThreshold = 0.66
    public static let supportedLanguages: Set<String> = ["en", "tr"]

    private let seed: SymbolSeed
    private let seedError: String?
    private let database: AppDatabase?
    /// Uzaktan kapatılabilir (M8-T3): kullanırken okunur.
    private let flags: LiveFlags
    private nonisolated var useEmbedding: Bool { flags[.symbolMapperML] }
    private let symbolExists: @Sendable (String) -> Bool
    private var memory: [String: SymbolMatch?] = [:]
    private var embeddings: [String: NLEmbedding?] = [:]
    private let logger = Log.logger(.language)

    /// - `userSeedURL`: kullanıcı eklemeleri (yoksa ya da bozuksa yok sayılır).
    /// - `symbolExists`: SF Symbol doğrulaması (testlerde değiştirilir).
    public init(database: AppDatabase?, flags: LiveFlags = LiveFlags(), userSeedURL: URL? = nil,
                bundledConcepts: [SymbolSeed.Concept]? = nil,
                symbolExists: @escaping @Sendable (String) -> Bool = SymbolMapper.systemSymbolExists) {
        var userConcepts: [SymbolSeed.Concept] = []
        if let userSeedURL, let data = try? Data(contentsOf: userSeedURL) {
            userConcepts = (try? SymbolSeed.decode(data)) ?? []
        }
        do {
            seed = SymbolSeed(concepts: try bundledConcepts ?? SymbolSeed.bundled(), userConcepts: userConcepts)
            seedError = nil
        } catch {
            seed = SymbolSeed(concepts: [], userConcepts: userConcepts)
            seedError = "seedUnavailable"
        }
        self.database = database
        self.flags = flags
        self.symbolExists = symbolExists
    }

    public var health: HealthState {
        seedError.map { .unavailable(reason: $0) } ?? .ok
    }

    /// Sistem Durumu açıklaması için.
    public nonisolated var seedWordCount: Int { seed.wordCount }
    public nonisolated var usesEmbedding: Bool { useEmbedding }

    public static let systemSymbolExists: @Sendable (String) -> Bool = { name in
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    /// Bir kelimenin simgesi; yoksa `nil`.
    public func match(_ word: String, language: String) async -> SymbolMatch? {
        guard Self.supportedLanguages.contains(language) else { return nil }
        let surface = WordNormalizer.surface(word, language: language)
        guard surface.count >= 2 else { return nil }
        let key = "\(language)|\(surface)"
        if let cached = memory[key] { return cached }

        var result: SymbolMatch?
        for candidate in WordNormalizer.candidates(surface, language: language) {
            if let entry = seed.entry(candidate, language: language) {
                result = resolve(entry.concept, source: entry.isUser ? .user : .seed, score: 1)
                break
            }
        }
        if result == nil, useEmbedding, Self.isExpandable(surface, language: language) {
            result = await expand(surface, language: language)
        }
        memory[key] = result
        return result
    }

    /// Belgedeki her kelimenin simgesi (satır → kelime). Zamanlı kelimesi olmayan satırlar boşluklardan bölünür
    /// (`LyricLineRaster.wordTexts` ile aynı sıra).
    public func matches(for document: LyricsDocument) async -> [[SymbolMatch?]] {
        let language = Self.language(of: document)
        var result: [[SymbolMatch?]] = []
        result.reserveCapacity(document.lines.count)
        for line in document.lines {
            let words = line.words.isEmpty ? line.text.split(whereSeparator: \.isWhitespace).map(String.init) : line.words.map(\.text)
            var row: [SymbolMatch?] = []
            row.reserveCapacity(words.count)
            for word in words {
                row.append(language == nil ? nil : await match(word, language: language!))
            }
            result.append(row)
        }
        return result
    }

    /// Belgenin dili ("en"/"tr"); belge dil bildirmiyorsa metinden tanınır.
    static func language(of document: LyricsDocument) -> String? {
        var code = document.language.map { String($0.prefix(2)).lowercased() }
        if code == nil {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(document.lines.prefix(40).map(\.text).joined(separator: "\n"))
            code = recognizer.dominantLanguage?.rawValue
        }
        guard let code, supportedLanguages.contains(code) else { return nil }
        return code
    }

    private func resolve(_ concept: SymbolSeed.Concept, source: SymbolMatch.Source, score: Double) -> SymbolMatch {
        let symbol = concept.symbol.flatMap { symbolExists($0) ? $0 : nil }
        return SymbolMatch(symbol: symbol, emoji: concept.emoji, source: source, score: score, concept: concept.key)
    }

    // MARK: Gömme genişletmesi

    static let englishStopwords: Set<String> = [
        "about", "after", "again", "also", "always", "another", "back", "been", "before", "being", "cause", "could",
        "does", "doing", "done", "down", "each", "even", "ever", "every", "from", "gonna", "gotta", "have", "having",
        "here", "into", "just", "know", "like", "little", "made", "make", "many", "maybe", "more", "most", "much",
        "must", "need", "never", "nothing", "only", "other", "over", "really", "same", "should", "some", "something",
        "still", "such", "than", "that", "their", "them", "then", "there", "these", "they", "thing", "things", "this",
        "those", "though", "through", "till", "very", "wanna", "want", "were", "what", "when", "where", "which",
        "while", "will", "with", "without", "would", "yeah", "your", "yours", "come", "came", "going", "gone", "take",
        "took", "tell", "told", "feel", "feeling", "give", "gave", "keep", "kept", "let's", "right", "around", "away",
        "baby", "girl", "boys", "nobody", "everybody", "everything", "anything", "someone", "anyone",
    ]

    static func isExpandable(_ word: String, language: String) -> Bool {
        guard word.count >= 4 else { return false }
        if language == "en" { return !englishStopwords.contains(word) }
        return true
    }

    private func embedding(for language: String) -> NLEmbedding? {
        if let cached = embeddings[language] { return cached }
        let value = NLEmbedding.wordEmbedding(for: NLLanguage(rawValue: language))
        embeddings[language] = value
        return value
    }

    private func expand(_ word: String, language: String) async -> SymbolMatch? {
        if let database, let record = try? await database.cachedSymbol(language: language, word: word) {
            guard record.source != .none, let emoji = record.emoji else { return nil }
            // Önbellekte kavram yok; simge ve emojiden geri bulunur (kavramlar arasında tekildir).
            let concept = seed.concepts.first { $0.emoji == emoji && $0.symbol == record.symbol }?.key ?? emoji
            return SymbolMatch(symbol: record.symbol.flatMap { symbolExists($0) ? $0 : nil }, emoji: emoji, source: .embedding,
                               score: record.score ?? 0, concept: concept)
        }
        guard let embedding = embedding(for: language), embedding.contains(word) else { return nil }
        var best: (word: String, similarity: Double)?
        for seedWord in seed.words(language: language) where embedding.contains(seedWord) {
            // `.cosine` mesafesi normalize vektörler arasındaki Öklid mesafesidir: d = √(2(1 − cos)) (ölçüm: ocean–sea
            // d 0,93 ↔ cos 0,57). Eşik gerçek kosinüse uygulanır.
            let distance = embedding.distance(between: word, and: seedWord, distanceType: .cosine)
            let similarity = 1 - distance * distance / 2
            if similarity > (best?.similarity ?? Self.similarityThreshold) { best = (seedWord, similarity) }
        }
        var result: SymbolMatch?
        if let best, let entry = seed.entry(best.word, language: language) {
            result = resolve(entry.concept, source: .embedding, score: best.similarity)
        }
        let record = SymbolCacheRecord(language: language, word: word, symbol: result?.symbol, emoji: result?.emoji,
                                       source: result == nil ? .none : .embedding, score: best?.similarity)
        do {
            try await database?.storeSymbol(record)
        } catch {
            logger.error("Simge önbelleğine yazılamadı: \(String(describing: error), privacy: .public)")
        }
        return result
    }
}
