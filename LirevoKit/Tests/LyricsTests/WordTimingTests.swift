// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Lyrics

/// M5-T6 kabul ölçütü: Türkçe, İngilizce, İspanyolca hece testleri (+ CJK ve rakam).
@Suite struct SyllableTests {
    static let turkish: [(String, Double)] = [
        ("merhaba", 3), ("gönül", 2), ("sevgilim", 3), ("İstanbul", 3), ("ağlamak", 3), ("şarkı", 2),
        ("yıldızlar", 3), ("çocukluğumuz", 5), ("gözlerin", 3), ("rüzgâr", 2), ("kalbim", 2), ("aşk", 1),
        ("bir", 1), ("öyle", 2), ("uykusuz", 3), ("değil", 2), ("hüzün", 2), ("sokaklar", 3), ("dönüyorum", 4),
        ("sevdalandım", 4), ("Gülpembe,", 3),
    ]
    static let english: [(String, Double)] = [
        ("love", 1), ("time", 1), ("make", 1), ("makes", 1), ("times", 1), ("loved", 1), ("wanted", 2), ("the", 1),
        ("table", 2), ("whale", 1), ("beautiful", 3), ("heart", 1), ("fire", 1), ("starting", 2), ("deep", 1),
        ("rolling", 2), ("night", 1), ("you", 1), ("yes", 1), ("eyes", 1), ("boxes", 2), ("places", 2),
        ("changes", 2), ("called", 1), ("needed", 2), ("played", 1), ("music", 2), ("baby", 2), ("people", 2),
        ("little", 2), ("dance", 1), ("tonight", 2), ("forever", 3), ("I", 1), ("I'm", 1), ("don't", 1),
        ("heaven", 2), ("alone", 2), ("free", 1),
    ]
    static let spanish: [(String, Double)] = [
        ("corazón", 3), ("noche", 2), ("bailar", 2), ("quiero", 2), ("país", 2), ("día", 2), ("poeta", 3),
        ("ciudad", 2), ("hoy", 1), ("muy", 1), ("y", 1), ("que", 1), ("guitarra", 3), ("amor", 2), ("canción", 2),
        ("oído", 3), ("agua", 2), ("feo", 2), ("rey", 1), ("corre", 2), ("mañana", 3), ("también", 2),
        ("Despacito", 4), ("¡Corre!", 2),
    ]

    @Test(arguments: turkish) func turkishWords(word: String, expected: Double) {
        #expect(Syllables.count(word, language: "tr") == expected)
    }

    @Test(arguments: english) func englishWords(word: String, expected: Double) {
        #expect(Syllables.count(word, language: "en") == expected)
    }

    @Test(arguments: spanish) func spanishWords(word: String, expected: Double) {
        #expect(Syllables.count(word, language: "es-MX") == expected)
    }

    @Test func cjkDigitsAndPunctuation() {
        #expect(Syllables.count("夜に", language: "ja") == 2)
        #expect(Syllables.count("きゃ", language: "ja") == 1)
        #expect(Syllables.count("サラリーマン", language: "ja") == 6)
        #expect(Syllables.count("사랑해", language: "ko") == 3)
        #expect(Syllables.count("愛", language: nil) == 1)
        #expect(Syllables.count("2026", language: "en") == 4)
        #expect(Syllables.count("100", language: "tr") == 3)
        #expect(Syllables.count("—", language: "en") == 0.5)
        #expect(Syllables.count("hello", language: nil) == 2)            // dil yok: ünlü grupları
    }
}

@Suite struct WordTimingEstimatorTests {
    @Test func spreadsBySyllablesWithBreathAndPause() {
        // "merhaba" 3, "dünya," 2, "selam" 2 + 0,5 (virgülden sonra). Toplam 7,5; pencere 10 sn → kullanılabilir 8,8 sn.
        let t = WordTimingEstimator.estimate(["merhaba", "dünya,", "selam"], start: 10, end: 20, language: "tr")
        let unit = 8.8 / 7.5
        #expect(abs(t[0].start - 10) < 1e-9 && abs(t[0].end - (10 + 3 * unit)) < 1e-9)
        #expect(abs(t[1].start - t[0].end) < 1e-9 && abs(t[1].end - (t[1].start + 2 * unit)) < 1e-9)
        #expect(abs(t[2].end - 18.8) < 1e-9)                         // son 1,2 sn nefes payı
        #expect(WordTimingEstimator.estimate([], start: 0, end: 1, language: nil).isEmpty)
        // Sıfır genişlikli pencere: hepsi başlangıçta.
        #expect(WordTimingEstimator.estimate(["a", "b"], start: 5, end: 5, language: "en").allSatisfy { $0.start == 5 && $0.end == 5 })
    }

    @Test func openLineDurationIsCapped() {
        #expect(abs(WordTimingEstimator.openLineDuration("love you", language: "en") - 0.9) < 1e-9)
        #expect(WordTimingEstimator.openLineDuration(String(repeating: "merhaba ", count: 20), language: "tr") == 8)
    }

    @Test func tokenizesJapaneseByCharacterButKeepsKoreanWords() {
        #expect(WordTimingEstimator.tokens("君はそう決めた", language: "ja") == ["君", "は", "そ", "う", "決", "め", "た"])
        #expect(WordTimingEstimator.tokens("きゃーっ、夜！", language: "ja") == ["きゃー", "っ、", "夜！"])
        #expect(WordTimingEstimator.tokens("사랑해 너를", language: "ko") == ["사랑해", "너를"])
        #expect(WordTimingEstimator.tokens("Love 夜に駆ける", language: nil) == ["Love", "夜", "に", "駆", "け", "る"])
        #expect(WordTimingEstimator.tokens("hello  world", language: "en") == ["hello", "world"])
    }

    @Test func detectsLanguageFromText() {
        #expect(WordTimingEstimator.detectLanguage("Sabah ışığı pencereden süzülür, kağıttan gemiler yola çıkar") == "tr")
        #expect(WordTimingEstimator.detectLanguage("Paper ships are sailing out tonight, following the harbor lights") == "en")
        #expect(WordTimingEstimator.detectLanguage("kısa") == nil)
    }
}

@Suite struct DocumentBuilderTests {
    func result(_ text: String, format: LyricsFormat? = nil, language: String? = "en") throws -> LyricsResult {
        LyricsResult(provider: .lrclib, raw: text, parsed: try LyricsParser.parse(text, format: format), language: language)
    }

    /// M5-T15: senkronsuz söz için yavaş kayan belge: satırlar parçanın %6'sından %94'üne, uzunlukla orantılı, kesintisiz;
    /// kelime zamanı yok. Süre bilinmiyorsa satır başına 4 sn.
    @Test func unsyncedDocumentSpreadsLines() throws {
        let plain = try result("short one\n\na much longer line of plain words here\nend", format: .plain)
        let doc = try #require(LyricsDocumentBuilder.buildUnsynced(plain, trackID: "u", trackDuration: 200))
        #expect(doc.lines.map(\.text) == ["short one", "a much longer line of plain words here", "end"])
        #expect(doc.lines.allSatisfy(\.words.isEmpty) && !doc.isInstrumental)
        #expect(abs(doc.lines[0].start - 12) < 1e-9 && abs(doc.lines[2].end - 188) < 1e-9)
        #expect(zip(doc.lines, doc.lines.dropFirst()).allSatisfy { abs($0.end - $1.start) < 1e-9 })
        #expect(doc.lines[1].end - doc.lines[1].start > 3 * (doc.lines[0].end - doc.lines[0].start))
        let noDuration = try #require(LyricsDocumentBuilder.buildUnsynced(plain, trackID: "u", trackDuration: nil))
        #expect(abs(noDuration.lines.last!.end - (2 + 3 * 4)) < 1e-9)
        #expect(LyricsDocumentBuilder.buildUnsynced(LyricsResult(provider: .lrclib, raw: "", parsed: ParsedLyrics(format: .plain, lines: [])), trackID: "u", trackDuration: 100) == nil)
    }

    @Test func lineEndsFromNextLineGapsAndOpenLast() throws {
        let doc = try #require(LyricsDocumentBuilder.build(try result("""
            [00:01.00]first line here
            [00:05.00]second line
            [00:08.00]
            [00:12.00]love you
            """), trackID: "t"))
        #expect(doc.lines.map(\.text) == ["first line here", "second line", "love you"])
        #expect(doc.lines.map(\.index) == [0, 1, 2])
        #expect(doc.lines[0].end == 5 && doc.lines[1].end == 8)          // boş satır bitirir
        #expect(abs(doc.lines[2].end - 12.9) < 1e-9)                    // 2 hece × 0,45
        #expect(doc.quality == .estimated && doc.lines.allSatisfy { $0.words.allSatisfy { $0.quality == .estimated } })
        #expect(doc.lines[0].words.map(\.text) == ["first", "line", "here"])
        #expect(doc.lines[0].words.first?.start == 1 && doc.lines[0].words.last!.end <= 5 * 0.88 + 1 * 0.12 + 1e-9)
    }

    @Test func openLastLineDoesNotPassTrackEnd() throws {
        let doc = try #require(LyricsDocumentBuilder.build(try result("[03:00.00]" + String(repeating: "merhaba ", count: 20), language: "tr"),
                                                           trackID: "t", trackDuration: 182))
        #expect(doc.lines[0].end == 182)
    }

    @Test func exactWordsAreKeptAndCompleted() throws {
        let doc = try #require(LyricsDocumentBuilder.build(try result("[00:05.00]<00:05.00>Copper <00:05.60>morning\n[00:08.00]next"),
                                                           trackID: "t"))
        let words = doc.lines[0].words
        #expect(words.map(\.quality) == [.exact, .exact])
        #expect(words[0].end == 5.6 && words[1].end == 8)                // son kelime satır sonunda
        #expect(doc.quality == .estimated)                               // ikinci satır tahmin
        let ttml = try #require(LyricsDocumentBuilder.build(try result(
            #"<tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1s" end="2s"><span begin="1s" end="1.5s">a</span> <span begin="1.5s" end="2s">b</span></p></body></tt>"#),
            trackID: "t"))
        #expect(ttml.quality == .exact && ttml.lines[0].end == 2)
    }

    @Test func duplicateTimestampsGetMinimalWindow() throws {
        let doc = try #require(LyricsDocumentBuilder.build(try result("[00:01.00]one\n[00:01.00]two\n[00:03.00]three"), trackID: "t"))
        #expect(doc.lines[0].end == 3 || doc.lines[0].end > doc.lines[0].start)
        #expect(doc.lines.allSatisfy { $0.end > $0.start })
    }

    @Test func unsyncedGivesNoDocumentAndInstrumentalIsEmpty() throws {
        #expect(LyricsDocumentBuilder.build(try result("just words\nno timing"), trackID: "t") == nil)
        let instrumental = LyricsResult(provider: .lrclib, raw: "", parsed: ParsedLyrics(format: .plain, lines: []), isInstrumental: true)
        let doc = try #require(LyricsDocumentBuilder.build(instrumental, trackID: "t"))
        #expect(doc.isInstrumental && doc.lines.isEmpty)
    }

    @Test func languageIsDetectedWhenSourceHasNone() throws {
        let doc = try #require(LyricsDocumentBuilder.build(try result("[00:01.00]Sabah ışığı pencereden süzülür\n[00:04.00]Kağıttan gemiler yola çıkar",
                                                                       language: nil), trackID: "t"))
        #expect(doc.language == "tr")
    }
}
