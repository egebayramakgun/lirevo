// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Lyrics

@Suite struct LyricsTimelineTests {
    /// Satır 0: 1–5 sn (kelimeler 1–2, 2–3,5, 3,5–4,4); boşluk 5–8; satır 1: 8–12 (kelime 9–11, satır başı boşluklu).
    static let document = LyricsDocument(trackID: "t", provider: .local, language: "en", isInstrumental: false, lines: [
        LyricLine(index: 0, start: 1, end: 5, text: "one two three", words: [
            LyricWord(text: "one", start: 1, end: 2, quality: .exact),
            LyricWord(text: "two", start: 2, end: 3.5, quality: .exact),
            LyricWord(text: "three", start: 3.5, end: 4.4, quality: .exact),
        ]),
        LyricLine(index: 1, start: 8, end: 12, text: "four", words: [
            LyricWord(text: "four", start: 9, end: 11, quality: .estimated),
        ]),
    ], quality: .estimated)

    let timeline = LyricsTimeline(document: document)

    @Test func beforeFirstLine() {
        let f = timeline.frame(at: 0.4)
        #expect(f.lineIndex == nil && f.previousLineIndex == nil && f.nextLineIndex == 0)
        #expect(abs((f.timeToNextLine ?? 0) - 0.6) < 1e-9)
        #expect(f.focusLineIndex() == 0)                              // 0,6 sn kala öne alınır
        #expect(timeline.frame(at: -5).focusLineIndex() == 0)          // önceki yok → sonraki
    }

    /// M5-T15: ≥ 5 sn satırsız boşluk (giriş dahil) enstrümantal ara; önceki satırdan sonra 0,8 sn o satır kalır,
    /// sonraki satırdan 1,2 sn önce satır geri gelir. Kısa boşluk ara değildir.
    @Test func instrumentalBreaks() {
        let line = { (i: Int, start: Double, end: Double) in
            LyricLine(index: i, start: start, end: end, text: "line \(i)", words: [LyricWord(text: "line", start: start, end: end, quality: .estimated)])
        }
        let tl = LyricsTimeline(document: LyricsDocument(trackID: "b", provider: .local, language: "en", isInstrumental: false,
                                                         lines: [line(0, 12, 15), line(1, 17, 20), line(2, 30, 33)], quality: .estimated))
        // Giriş 0–12: ara, 10,8'den itibaren satır 0 hazırlanır.
        #expect(tl.frame(at: 0).isInstrumentalBreak && tl.frame(at: 10.7).isInstrumentalBreak)
        #expect(!tl.frame(at: 10.9).isInstrumentalBreak)
        // 15–17 kısa boşluk: ara değil.
        #expect(!tl.frame(at: 16).isInstrumentalBreak)
        // 20–30: 20,8'den 28,8'e kadar ara.
        #expect(!tl.frame(at: 20.5).isInstrumentalBreak)
        #expect(tl.frame(at: 21).isInstrumentalBreak && tl.frame(at: 28.7).isInstrumentalBreak)
        #expect(!tl.frame(at: 28.9).isInstrumentalBreak && !tl.frame(at: 31).isInstrumentalBreak)
        // Son satırdan sonra (çıkış süresi bilinmiyor) ara gösterilmez.
        #expect(!tl.frame(at: 60).isInstrumentalBreak)
        // Fixture: giriş 1 sn ve 5–8 boşluğu kısa.
        #expect(!timeline.frame(at: 0.2).isInstrumentalBreak && !timeline.frame(at: 6).isInstrumentalBreak)
    }

    @Test func activeLineWordAndProgress() {
        let f = timeline.frame(at: 2.75)
        #expect(f.lineIndex == 0 && f.wordIndex == 1)
        #expect(abs(f.wordProgress - 0.5) < 1e-9 && abs(f.lineProgress - 0.4375) < 1e-9)
        #expect(f.nextLineIndex == 1 && f.previousLineIndex == nil)
        // Kelime sınırı: başlangıç dahil.
        #expect(timeline.frame(at: 2).wordIndex == 1 && timeline.frame(at: 2).wordProgress == 0)
    }

    @Test func wordGapKeepsLastWordLit() {
        let f = timeline.frame(at: 4.7)                               // son kelime 4,4'te bitti, satır 5'e kadar
        #expect(f.lineIndex == 0 && f.wordIndex == 2 && f.wordProgress == 1)
    }

    @Test func lineStartedBeforeFirstWord() {
        let f = timeline.frame(at: 8.5)
        #expect(f.lineIndex == 1 && f.wordIndex == nil && f.wordProgress == 0)
        #expect(f.previousLineIndex == 0 && f.nextLineIndex == nil && f.timeToNextLine == nil)
    }

    @Test func gapBetweenLines() {
        let early = timeline.frame(at: 6)
        #expect(early.lineIndex == nil && early.previousLineIndex == 0 && early.nextLineIndex == 1)
        #expect(early.focusLineIndex() == 0)
        let late = timeline.frame(at: 7.5)
        #expect(late.focusLineIndex() == 1 && late.focusLineIndex(leadIn: 0.2) == 0)
    }

    @Test func afterLastLine() {
        let f = timeline.frame(at: 30)
        #expect(f.lineIndex == nil && f.previousLineIndex == 1 && f.nextLineIndex == nil && f.focusLineIndex() == 1)
    }

    @Test func overlappingLinesKeepEarlierActive() {
        let doc = LyricsDocument(trackID: "t", provider: .local, language: nil, isInstrumental: false, lines: [
            LyricLine(index: 0, start: 0, end: 10, text: "long", words: []),
            LyricLine(index: 1, start: 2, end: 4, text: "short", words: []),
        ], quality: .estimated)
        let tl = LyricsTimeline(document: doc)
        #expect(tl.frame(at: 3).lineIndex == 1)                       // en son başlayan, sürüyor
        #expect(tl.frame(at: 6).lineIndex == 0)                       // kısa bitti, uzun sürüyor
    }

    @Test func unsortedLinesAndEmptyDocument() {
        let doc = LyricsDocument(trackID: "t", provider: .local, language: nil, isInstrumental: false, lines: [
            LyricLine(index: 1, start: 5, end: 6, text: "b", words: []),
            LyricLine(index: 0, start: 1, end: 2, text: "a", words: []),
        ], quality: .estimated)
        #expect(LyricsTimeline(document: doc).frame(at: 1.5).lineIndex.map { LyricsTimeline(document: doc).lines[$0].text } == "a")
        let empty = LyricsTimeline(document: LyricsDocument(trackID: "t", provider: .local, language: nil, isInstrumental: true, lines: [], quality: .exact))
        #expect(empty.frame(at: 10) == .empty(at: 10))
    }

    @Test func binarySearch() {
        #expect(LyricsTimeline.lastIndex([], notAfter: 1) == -1)
        #expect(LyricsTimeline.lastIndex([1, 2, 3], notAfter: 0.5) == -1)
        #expect(LyricsTimeline.lastIndex([1, 2, 3], notAfter: 2) == 1)
        #expect(LyricsTimeline.lastIndex([1, 2, 3], notAfter: 9) == 2)
        #expect(LyricsTimeline.lastIndex([1, 1, 1], notAfter: 1) == 2)
    }

    /// Kabul ölçütü (M5-T8): ≤ 20 µs/sorgu. 400 satır × 12 kelimelik belgede rastgele zamanlarda 200.000 sorgu.
    @Test func queryIsUnderTwentyMicroseconds() {
        var lines: [LyricLine] = []
        var t = 0.0
        for i in 0..<400 {
            let words = (0..<12).map { j in LyricWord(text: "w\(j)", start: t + Double(j) * 0.3, end: t + Double(j + 1) * 0.3, quality: .estimated) }
            lines.append(LyricLine(index: i, start: t, end: t + 3.6, text: "line", words: words))
            t += 4
        }
        let tl = LyricsTimeline(document: LyricsDocument(trackID: "t", provider: .local, language: nil, isInstrumental: false,
                                                         lines: lines, quality: .estimated))
        var generator = SystemRandomNumberGenerator()
        let times = (0..<200_000).map { _ in Double.random(in: -10...(t + 10), using: &generator) }
        var sink = 0
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for time in times { sink &+= tl.frame(at: time).wordIndex ?? 0 }
        }
        let perQuery = Double(elapsed.components.attoseconds) / 1e12 / Double(times.count)
            + Double(elapsed.components.seconds) * 1e6 / Double(times.count)
        if ProcessInfo.processInfo.environment["LIREVO_PRINT_SCORES"] != nil {
            print(String(format: "SKOR zaman çizelgesi: %.3f µs/sorgu (sink %d)", perQuery, sink))
        }
        #expect(perQuery <= 20, "\(perQuery) µs/sorgu")
    }
}
