// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Lyrics
import Persistence
import Testing
@testable import Language

@Suite struct SymbolSeedTests {
    @Test func bundledSeedLoadsAndIsOurs() throws {
        let concepts = try SymbolSeed.bundled()
        let seed = SymbolSeed(concepts: concepts)
        #expect(concepts.count >= 100)
        #expect(seed.wordCount >= 300)                                  // ~300 kelime hedefi (trd §4.9)
        #expect(seed.words(language: "tr").count >= 150 && seed.words(language: "en").count >= 150)
        #expect(concepts.allSatisfy { !$0.emoji.isEmpty && !($0.en.isEmpty && $0.tr.isEmpty) })
        // Ek alınca başka kelimeye dönüşen kısa Türkçe kelimeler sözlükte yok.
        for word in ["ay", "yaz", "gül", "kazan", "düş", "yan", "ara", "kar", "sır", "iş", "kaç"] {
            #expect(seed.entry(word, language: "tr") == nil, "\(word)")
        }
    }

    /// Paketteki SF Symbol adlarının bu sistemde ne kadarı var (eksikler emojiye düşer).
    @Test func mostSymbolsExistOnThisSystem() throws {
        let symbols = try SymbolSeed.bundled().compactMap(\.symbol)
        let missing = symbols.filter { !SymbolMapper.systemSymbolExists($0) }
        #expect(Double(missing.count) / Double(symbols.count) < 0.05, "eksik: \(missing)")
    }

    @Test func userConceptsOverrideBundled() {
        let seed = SymbolSeed(concepts: [.init(symbol: "heart.fill", emoji: "❤️", en: ["love"])],
                              userConcepts: [.init(symbol: nil, emoji: "🥰", en: ["love"])])
        #expect(seed.entry("love", language: "en")?.concept.emoji == "🥰")
        #expect(seed.entry("love", language: "en")?.isUser == true)
    }
}

@Suite struct WordNormalizerTests {
    @Test func turkishStemsFindSeedWords() {
        func stems(_ w: String) -> [String] { WordNormalizer.candidates(w, language: "tr") }
        #expect(stems("kalbim").contains("kalp"))                       // yumuşama: kalb → kalp
        #expect(stems("Gözlerin").contains("göz"))                      // iki ek
        #expect(stems("aşk'ım").contains("aşk"))                        // kesme işareti
        #expect(stems("suyu").contains("su"))                           // kaynaştırma y'si
        #expect(stems("eller").contains("el"))
        #expect(stems("ağacın").contains("ağaç"))
        #expect(stems("yüreğim").contains("yürek"))
        #expect(stems("İstanbul").first == "istanbul")                  // Türkçe küçük harf
        #expect(!stems("elma").contains("el"))                          // kısa kökte yalnız iyelik/hâl eki
        #expect(!stems("işte").contains("iş"))                          // -de/-te kısa kökte kabul edilmez
    }

    @Test func englishLemmas() {
        #expect(WordNormalizer.candidates("Eyes,", language: "en").contains("eye"))
        #expect(WordNormalizer.candidates("burning", language: "en").contains("burn"))
        #expect(WordNormalizer.candidates("stories", language: "en").contains("story"))
        #expect(WordNormalizer.candidates("love's", language: "en").first == "love")
    }
}

@Suite struct SymbolMapperTests {
    static func mapper(database: AppDatabase? = nil, embedding: Bool = true, exists: @escaping @Sendable (String) -> Bool = { _ in true }) -> SymbolMapper {
        SymbolMapper(database: database, flags: LiveFlags(FeatureFlags(enabled: embedding ? [.symbolMapperML] : [])), symbolExists: exists)
    }

    @Test func seedMatchesInBothLanguages() async {
        let m = Self.mapper()
        #expect(await m.match("Kalbim", language: "tr")?.symbol == "heart.fill")
        #expect(await m.match("yıldızlar", language: "tr")?.concept == "star")
        #expect(await m.match("Tears", language: "en")?.emoji == "💧")
        #expect(await m.match("yağmurda", language: "tr")?.source == .seed)
        #expect(await m.match("ve", language: "tr") == nil)
        #expect(await m.match("corazón", language: "es") == nil)        // desteklenmeyen dil
        #expect(await m.match("kara", language: "tr") == nil)           // kar ↛ kara
    }

    @Test func missingSymbolFallsBackToEmoji() async {
        let m = Self.mapper(exists: { $0 != "heart.fill" })
        let match = await m.match("love", language: "en")
        #expect(match?.symbol == nil && match?.emoji == "❤️")
    }

    /// Gömme genişletmesi: tohumda olmayan kelime en yakın kavrama (benzerlik > 0,66); işlev kelimeleri ve kısa
    /// kelimeler denenmez; bayrak kapalıyken yok.
    @Test func embeddingExpandsUnseenWords() async {
        let m = Self.mapper()
        let blaze = await m.match("blaze", language: "en")
        #expect(blaze?.concept == "fire" && blaze?.source == .embedding && (blaze?.score ?? 0) > 0.66)
        #expect(await m.match("champagne", language: "en")?.concept == "wine")
        #expect(await m.match("table", language: "en") == nil)
        // 0,62–0,64 aralığındaki anlamsız eşleşmeler eşiğin altında kalır.
        for word in ["hell", "crazy", "sweet", "forget"] { #expect(await m.match(word, language: "en") == nil, "\(word)") }
        #expect(await m.match("would", language: "en") == nil)
        #expect(await Self.mapper(embedding: false).match("blaze", language: "en") == nil)
    }

    @Test func embeddingResultsAreCached() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SymbolMapperTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let database = AppDatabase.open(at: root.appending(path: "test.sqlite"), eventBus: nil)
        let first = Self.mapper(database: database)
        _ = await first.match("blaze", language: "en")
        _ = await first.match("table", language: "en")
        let hit = try await database.cachedSymbol(language: "en", word: "blaze")
        #expect(hit?.source == .embedding && hit?.emoji == "🔥")
        let miss = try await database.cachedSymbol(language: "en", word: "table")
        #expect(miss?.source == SymbolCacheRecord.Source.none && miss?.emoji == nil)
        #expect(try await database.cachedSymbol(language: "en", word: "love") == nil)     // tohum önbelleğe yazılmaz
        // Yeni eşleyici önbellekten okur.
        #expect(await Self.mapper(database: database).match("blaze", language: "en")?.concept == "fire")
    }

    @Test func documentMatchesFollowWordOrder() async {
        let doc = LyricsDocument(trackID: "t", provider: .local, language: "tr", isInstrumental: false, lines: [
            LyricLine(index: 0, start: 0, end: 2, text: "Gece yağmur yağar", words: [
                LyricWord(text: "Gece", start: 0, end: 0.5, quality: .exact),
                LyricWord(text: "yağmur", start: 0.5, end: 1, quality: .exact),
                LyricWord(text: "yağar", start: 1, end: 2, quality: .exact),
            ]),
            LyricLine(index: 1, start: 2, end: 4, text: "kalbim  sende", words: []),
        ], quality: .exact)
        let matches = await Self.mapper().matches(for: doc)
        #expect(matches.count == 2 && matches[0].count == 3 && matches[1].count == 2)
        #expect(matches[0][0]?.concept == "night" && matches[0][1]?.concept == "rain" && matches[0][2] == nil)
        #expect(matches[1][0]?.concept == "heart")
    }

    @Test func languageIsRecognizedWhenMissing() {
        let doc = LyricsDocument(trackID: "t", provider: .local, language: nil, isInstrumental: false, lines: [
            LyricLine(index: 0, start: 0, end: 1, text: "Gözlerin denizin mavisi kadar derin", words: []),
            LyricLine(index: 1, start: 1, end: 2, text: "Bu gece seninle yürümek istiyorum", words: []),
        ], quality: .estimated)
        #expect(SymbolMapper.language(of: doc) == "tr")
    }

    @Test func healthIsOkWithBundledSeed() async {
        #expect(await Self.mapper().health == .ok)
        #expect(Self.mapper().seedWordCount >= 300)
    }
}
