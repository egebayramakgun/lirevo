// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Lyrics

private func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

private func close(_ a: TimeInterval?, _ b: TimeInterval, _ tolerance: TimeInterval = 1e-6) -> Bool {
    guard let a else { return false }
    return abs(a - b) < tolerance
}

struct LRCParserTests {
    @Test func basicFixture() throws {
        let doc = try LyricsParser.parse(fixture("basic.lrc"))
        #expect(doc.format == .lrc && doc.isSynced && !doc.hasWordTiming)
        #expect(doc.metadata["ti"] == "Kağıt Gemiler" && doc.metadata["ar"] == "Lirevo Test Ensemble" && doc.metadata["length"] == "03:12")
        #expect(doc.lines.map(\.start) == [1, 12.5, 17.8, 23.15, 29, 31.25, 36.7, 65.4])
        #expect(doc.lines[0].text.isEmpty)                         // boş satır = sessiz aralık
        #expect(doc.lines[3].text == "Rüzgâr bizi bekler, dalgalar söyler")
        #expect(doc.lines[7].text == doc.lines[3].text)            // iki zaman etiketi → iki satır
        #expect(doc.lines.allSatisfy { $0.end == nil && $0.words.isEmpty })
    }

    @Test func offsetShiftsEarlierAndClampsAtZero() throws {
        let doc = try LRCParser.parse(fixture("offset.lrc"))
        #expect(doc.lines.map(\.start) == [0, 9.5])
    }

    @Test func timeTagVariants() {
        #expect(LRCParser.parseTime("01:02") == 62)
        #expect(close(LRCParser.parseTime("01:02.5"), 62.5))
        #expect(close(LRCParser.parseTime("01:02.50"), 62.5))
        #expect(close(LRCParser.parseTime("01:02.505"), 62.505))
        #expect(close(LRCParser.parseTime("01:02:50"), 62.5))
        #expect(LRCParser.parseTime("120:00") == 7200)
        for bad in ["1:60", "aa:bb", "01:02.5000", "+1:02", "01", "01:-2", "01:02.x", ""] {
            #expect(LRCParser.parseTime(Substring(bad)) == nil, "\(bad)")
        }
    }

    @Test func enhancedWordTags() throws {
        let doc = try LyricsParser.parse(fixture("enhanced.lrc"))
        #expect(doc.format == .elrc && doc.hasWordTiming)
        let first = doc.lines[0]
        #expect(first.text == "Every lantern on the hill")
        #expect(first.words.map(\.text) == ["Every", "lantern", "on", "the", "hill"])
        #expect(first.words.map(\.start) == [5, 5.4, 6.1, 6.3, 6.5])
        #expect(close(first.words.last?.end, 7.2))                 // sondaki boş etiket
        #expect(close(first.words[0].end, 5.4))
        // Bir etikette iki kelime: süre harf sayısıyla bölünür (counts=6, the=3 → 1 sn'nin 2/3'ü ve 1/3'ü).
        let second = doc.lines[1]
        #expect(second.words.map(\.text) == ["counts", "the", "steps"])
        #expect(close(second.words[0].start, 8) && close(second.words[0].end, 8 + 2.0 / 3))
        #expect(close(second.words[1].start, 8 + 2.0 / 3) && close(second.words[1].end, 9))
        // Etiketten önceki metin satır başında başlar; son kelimenin bitişi bilinmiyor.
        let third = doc.lines[2]
        #expect(third.words.map(\.text) == ["Lead-in", "words", "follow"])
        #expect(third.words.map(\.start) == [10, 10.5, 11])
        #expect(third.words.last?.end == nil)
    }

    @Test func malformedInputs() {
        #expect(throws: LyricsParseError.empty) { try LRCParser.parse("  \n\n ") }
        #expect(throws: LyricsParseError.noTimedLines) { try LRCParser.parse("[ti:Only metadata]\n[ar:Someone]") }
        #expect(throws: LyricsParseError.noTimedLines) { try LRCParser.parse("just text\nwithout tags") }
        #expect(throws: LyricsParseError.noTimedLines) { try LRCParser.parse("[99:99.99]bad time") }
        // Bozuk satırlar atlanır, geçerli olanlar kalır.
        let doc = try? LRCParser.parse("[00:01.00]ok\n[0x:01]bad\n[00:02.00]also ok\n[??]x")
        #expect(doc?.lines.map(\.text) == ["ok", "also ok"])
    }

    @Test func handlesCRLFAndBOM() throws {
        let doc = try LyricsParser.parse("\u{FEFF}[00:01.00]one\r\n[00:02.00]two\r\n")
        #expect(doc.lines.map(\.text) == ["one", "two"])
    }
}

struct TTMLParserTests {
    @Test func lineTimedFixture() throws {
        let doc = try LyricsParser.parse(fixture("lines.ttml"))
        #expect(doc.format == .ttml && !doc.hasWordTiming)
        #expect(doc.metadata["language"] == "en")
        #expect(doc.lines.count == 3)                                // zamansız satır atlandı
        #expect(doc.lines[0].text == "The harbor glass is cold tonight")
        #expect(close(doc.lines[0].start, 4) && close(doc.lines[0].end, 8.5))
        #expect(close(doc.lines[1].start, 9.25) && close(doc.lines[1].end, 12))
        #expect(close(doc.lines[2].start, 14.5) && close(doc.lines[2].end, 16))
    }

    @Test func wordTimedFixtureMergesSyllablesAndSkipsBackground() throws {
        let doc = try LyricsParser.parse(fixture("words.ttml"))
        #expect(doc.metadata["language"] == "tr" && doc.hasWordTiming)
        let line = doc.lines[0]
        #expect(line.text == "Yıldızlar söndü, şehir")
        #expect(line.words.map(\.text) == ["Yıldızlar", "söndü,", "şehir"])
        #expect(close(line.words[0].start, 62.1) && close(line.words[0].end, 63.3))
        #expect(close(line.words[1].start, 63.4) && close(line.words[1].end, 64.5))
        #expect(close(line.start, 62.1) && close(line.end, 65.9))
        // `p` zamanı yoksa kelimelerden.
        let second = doc.lines[1]
        #expect(second.words.map(\.text) == ["gece", "uzun"])
        #expect(close(second.start, 66) && close(second.end, 67.2))
    }

    @Test func timeExpressions() {
        #expect(close(TTMLParser.parseTime("00:01:02.500"), 62.5))
        #expect(close(TTMLParser.parseTime("1:02.5"), 62.5))
        #expect(close(TTMLParser.parseTime("62.5"), 62.5))
        #expect(close(TTMLParser.parseTime("12.5s"), 12.5))
        #expect(close(TTMLParser.parseTime("450ms"), 0.45))
        #expect(close(TTMLParser.parseTime("1.5m"), 90))
        #expect(close(TTMLParser.parseTime("00:00:01:15"), 1.5))           // 30 fps
        #expect(close(TTMLParser.parseTime("00:00:01:15", frameRate: 25), 1.6))
        for bad in ["", "abc", "1:2:3:4:5", "1.5:02", "00:61", "-1s"] {
            #expect(TTMLParser.parseTime(bad) == nil, "\(bad)")
        }
    }

    @Test func malformedInputs() {
        #expect(throws: LyricsParseError.self) { try TTMLParser.parse("<tt><body><p begin=\"1s\">unclosed</body></tt>") }
        #expect(throws: LyricsParseError.noTimedLines) { try TTMLParser.parse("<tt><body><div><p>no time</p></div></body></tt>") }
        #expect(throws: LyricsParseError.malformed("tt öğesi yok")) { try TTMLParser.parse("<html><p begin=\"1s\">x</p></html>") }
        #expect(throws: LyricsParseError.empty) { try TTMLParser.parse("") }
    }
}

struct LyricsfileParserTests {
    @Test func fixtureWithWordsQuotesAndPlainBlock() throws {
        let doc = try LyricsParser.parse(fixture("lyricsfile.yaml"))
        #expect(doc.format == .lyricsfile && doc.hasWordTiming)
        #expect(doc.metadata["language"] == "en" && doc.metadata["instrumental"] == "false" && doc.metadata["album"] == "21")
        #expect(doc.metadata["version"] == "1.0")
        #expect(doc.lines.count == 3)
        let first = doc.lines[0]
        #expect(first.text == "Copper morning on the stairs")
        #expect(first.words.map(\.text) == ["Copper", "morning", "on", "the", "stairs"])
        #expect(close(first.start, 5.18) && close(first.end, 9.412))
        #expect(close(first.words[0].end, 5.6) && close(first.words.last?.end, 9.412))   // son kelime satır sonunda biter
        let second = doc.lines[1]
        #expect(second.text == "Don't wait: say \"hello\", friend")
        #expect(second.words.map(\.text) == ["Don't", "wait:", "say \"hello\",", "friend"])
        #expect(doc.lines[2].words.isEmpty && doc.lines[2].text == "no word timing here")
    }

    @Test func yamlSubset() throws {
        let value = try MiniYAML.parse("""
        a: 1
        b: 'it''s'
        c: "tab\\tand \\u00e7"
        d: { x: 1, y: two }
        e: []
        f:
        - p
        - q: 3
          r: 4
        g: |
          line one
            indented
        h: >
          folded
          text
        i: ~
        # yorum
        j: plain # sonda yorum
        """)
        guard case let .mapping(m) = value else { Issue.record("eşleme değil"); return }
        #expect(m["a"] == .scalar("1") && m["b"] == .scalar("it's") && m["c"] == .scalar("tab\tand ç"))
        #expect(m["d"] == .mapping(["x": .scalar("1"), "y": .scalar("two")]))
        #expect(m["e"] == .sequence([]))
        #expect(m["f"] == .sequence([.scalar("p"), .mapping(["q": .scalar("3"), "r": .scalar("4")])]))
        #expect(m["g"] == .scalar("line one\n  indented"))
        #expect(m["h"] == .scalar("folded text"))
        #expect(m["i"] == .null && m["j"] == .scalar("plain"))
    }

    @Test func malformedInputs() {
        #expect(throws: LyricsParseError.empty) { try LyricsfileParser.parse("") }
        #expect(throws: LyricsParseError.malformed("lines yok")) { try LyricsfileParser.parse("version: '1.0'\nmetadata:\n  title: x\n") }
        #expect(throws: LyricsParseError.self) { try LyricsfileParser.parse("lines:\n- text: 'unterminated\n  start_ms: 1\n") }
        #expect(throws: LyricsParseError.noTimedLines) { try LyricsfileParser.parse("lines:\n- text: no start\n") }
        #expect(throws: LyricsParseError.self) { try LyricsfileParser.parse("lines: [1, 2]\n") }
    }
}

struct DetectionTests {
    @Test func detectsEachFormat() throws {
        #expect(LyricsParser.detect(try fixture("basic.lrc")) == .lrc)
        #expect(LyricsParser.detect(try fixture("enhanced.lrc")) == .lrc)     // ayrıştırınca elrc
        #expect(LyricsParser.detect(try fixture("lines.ttml")) == .ttml)
        #expect(LyricsParser.detect("<tt xmlns=\"x\"></tt>") == .ttml)
        #expect(LyricsParser.detect(try fixture("lyricsfile.yaml")) == .lyricsfile)
        #expect(LyricsParser.detect("Just some words\nand more") == .plain)
    }

    @Test func plainText() throws {
        let doc = try LyricsParser.parse("  First line \n\n\nSecond   line\n")
        #expect(doc.format == .plain && !doc.isSynced)
        #expect(doc.lines.map(\.text) == ["First line", "Second line"])
        #expect(throws: LyricsParseError.empty) { try PlainTextParser.parse("\n \n") }
    }

    @Test func explicitFormatOverridesDetection() {
        #expect(throws: LyricsParseError.self) { try LyricsParser.parse("[00:01.00]x", format: .ttml) }
    }

    @Test func timingQualityOrder() {
        #expect(TimingQuality.estimated < .aligned && TimingQuality.aligned < .exact)
        #expect([TimingQuality.exact, .estimated, .exact].min() == .estimated)
    }
}
