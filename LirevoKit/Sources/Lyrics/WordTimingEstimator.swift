// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import NaturalLanguage

/// Kelime zamanı tahmini (M5-T6, docs/trd.md §4.2): kaynak yalnız satır zamanı verdiğinde kelimeler satır
/// penceresine hece ağırlığıyla yayılır. Kalite `estimated`; arayüz yumuşak dolgu kullanır (docs/spikes/S4.md).
public enum WordTimingEstimator {
    /// Satır sonunda nefes payı (pencerenin bu kadarı boş kalır).
    public static let breathFraction = 0.12
    /// Noktalamadan sonra gelen kelimeye eklenen duraklama ağırlığı.
    public static let pauseWeight = 0.5
    /// Bitişi bilinmeyen son satır: en çok bu kadar ve hece başına bu kadar.
    public static let maxOpenLineDuration: TimeInterval = 8
    public static let secondsPerSyllable: TimeInterval = 0.45

    /// Kelimelerin `[start, end)` aralıkları. Pencere `[start, end)`; son kelime nefes payından önce biter.
    public static func estimate(_ words: [String], start: TimeInterval, end: TimeInterval, language: String?)
        -> [(start: TimeInterval, end: TimeInterval)] {
        guard !words.isEmpty else { return [] }
        let weights = self.weights(words, language: language)
        let total = weights.reduce(0, +)
        let usable = max(end - start, 0) * (1 - breathFraction)
        var t = start
        var out: [(TimeInterval, TimeInterval)] = []
        for w in weights {
            let d = total > 0 ? usable * w / total : 0
            out.append((t, t + d))
            t += d
        }
        return out
    }

    static func weights(_ words: [String], language: String?) -> [Double] {
        words.enumerated().map { i, word in
            var w = Syllables.count(word, language: language)
            if i > 0, let last = words[i - 1].last, pausePunctuation.contains(last) { w += pauseWeight }
            return w
        }
    }

    static let pausePunctuation: Set<Character> = [",", ".", ";", ":", "!", "?", "…", "、", "。", "，", "！", "？", "—", "–"]

    /// Bitişi bilinmeyen satırın süresi: hece × 0,45 sn, en çok 8 sn.
    public static func openLineDuration(_ text: String, language: String?) -> TimeInterval {
        let syllables = tokens(text, language: language).reduce(0) { $0 + Syllables.count($1, language: language) }
        return min(maxOpenLineDuration, max(secondsPerSyllable, secondsPerSyllable * syllables))
    }

    /// Satırı kelimelere böler. Boşluksuz Japonca/Çince parçalar karakterlere ayrılır (küçük kana, uzatma işareti ve
    /// noktalama bir öncekine katılır); Korece boşlukla yazıldığı için kelime kalır.
    public static func tokens(_ text: String, language: String?) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let lang = language.map(Syllables.primary)
        guard lang == "ja" || lang == "zh" || (lang == nil && words.contains(where: containsKanaOrHan)) else { return words }
        return words.flatMap(splitCJK)
    }

    static func containsKanaOrHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    static func splitCJK(_ word: String) -> [String] {
        var out: [String] = []
        var latin = ""
        for ch in word {
            let scalar = ch.unicodeScalars.first!
            let attaches = Syllables.isSmallKana(scalar) || scalar.value == 0x30FC || !(ch.isLetter || ch.isNumber)
            if Syllables.isCJK(scalar) && !Syllables.isSmallKana(scalar) && scalar.value != 0x30FC {
                if !latin.isEmpty { out.append(latin); latin = "" }
                out.append(String(ch))
            } else if attaches, !latin.isEmpty {
                latin.append(ch)
            } else if attaches, !out.isEmpty {
                out[out.count - 1].append(ch)
            } else {
                latin.append(ch)
            }
        }
        if !latin.isEmpty { out.append(latin) }
        return out
    }

    /// Belgenin dili: kaynak verdiyse o, değilse metinden (en az 20 harf ve güven ≥ 0,5).
    public static func detectLanguage(_ text: String) -> String? {
        guard text.filter(\.isLetter).count >= 20 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5 else { return nil }
        return language.rawValue
    }
}

/// `ParsedLyrics` → `LyricsDocument` (M5-T6): satır bitişleri tamamlanır, kelime zamanı yoksa tahmin edilir.
///
/// - Satır bitişi: kaynaktaki bitiş (TTML, lyricsfile), yoksa sonraki satırın (boş satır dahil) başlangıcı, yoksa
///   `openLineDuration` (parça süresi biliniyorsa onu aşmaz). Bitiş her zaman başlangıçtan sonradır.
/// - Boş satırlar (sessiz aralık) yalnız önceki satırı bitirir, belgeye girmez.
/// - Kaynakta kelime zamanı olan satır `exact` (kelime bitişleri sonraki kelimeye/satır sonuna tamamlanır), olmayan
///   `estimated`. Belge kalitesi satırların en düşüğü.
/// - Senkronsuz (düz metin) söz için `nil`: söz katmanı gösterilmez (docs/app_flow.md §3).
public enum LyricsDocumentBuilder {
    public static func build(_ result: LyricsResult, trackID: String, trackDuration: TimeInterval? = nil) -> LyricsDocument? {
        guard result.isUsable else { return nil }
        let language = result.language ?? (result.parsed.lines.isEmpty ? nil
            : WordTimingEstimator.detectLanguage(result.parsed.lines.map(\.text).joined(separator: "\n")))
        let lines = buildLines(result.parsed, language: language, trackDuration: trackDuration)
        let quality = lines.compactMap { $0.words.map(\.quality).min() }.min() ?? .exact
        return LyricsDocument(trackID: trackID, provider: result.provider, language: language, isInstrumental: result.isInstrumental,
                              lines: lines, quality: quality)
    }

    /// Yalnız senkronsuz söz için "yavaş kayan" belge (docs/app_flow.md §3, kullanıcı isterse): satırlar parçanın
    /// %6'sından %94'üne, metin uzunluğuyla orantılı dağıtılır. Kelime zamanı yok (dolgu yapılmaz, satır bütün yanar).
    /// Süre bilinmiyorsa satır başına `unsyncedLineFallback`.
    public static func buildUnsynced(_ result: LyricsResult, trackID: String, trackDuration: TimeInterval?) -> LyricsDocument? {
        let texts = result.parsed.lines.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !texts.isEmpty else { return nil }
        let weights = texts.map { Double(max($0.count, 8)) }
        let total = weights.reduce(0, +)
        let span: (start: Double, length: Double) = if let trackDuration, trackDuration > 0 {
            (trackDuration * 0.06, trackDuration * 0.88)
        } else {
            (2, Double(texts.count) * unsyncedLineFallback)
        }
        var start = span.start
        var lines: [LyricLine] = []
        for (i, text) in texts.enumerated() {
            let length = span.length * weights[i] / total
            lines.append(LyricLine(index: i, start: start, end: start + length, text: text, words: []))
            start += length
        }
        let language = result.language ?? WordTimingEstimator.detectLanguage(texts.joined(separator: "\n"))
        return LyricsDocument(trackID: trackID, provider: result.provider, language: language, isInstrumental: false,
                              lines: lines, quality: .estimated)
    }

    static let unsyncedLineFallback: TimeInterval = 4

    static func buildLines(_ parsed: ParsedLyrics, language: String?, trackDuration: TimeInterval?) -> [LyricLine] {
        let source = parsed.lines.sorted { $0.start < $1.start }
        var out: [LyricLine] = []
        for (i, line) in source.enumerated() where !line.text.isEmpty {
            let next = source[(i + 1)...].first { $0.start > line.start }?.start
            var end = line.end ?? next ?? line.start + WordTimingEstimator.openLineDuration(line.text, language: language)
            if line.end == nil, next == nil, let trackDuration, trackDuration > line.start { end = min(end, trackDuration) }
            if let next, line.end == nil { end = min(end, next) }
            end = max(end, line.start + 0.05)
            let words: [LyricWord]
            if line.words.isEmpty {
                let tokens = WordTimingEstimator.tokens(line.text, language: language)
                words = zip(tokens, WordTimingEstimator.estimate(tokens, start: line.start, end: end, language: language))
                    .map { LyricWord(text: $0, start: $1.start, end: $1.end, quality: .estimated) }
            } else {
                words = line.words.enumerated().map { j, w in
                    let wordEnd = w.end ?? (j + 1 < line.words.count ? line.words[j + 1].start : end)
                    return LyricWord(text: w.text, start: w.start, end: max(wordEnd, w.start), quality: .exact)
                }
            }
            out.append(LyricLine(index: out.count, start: line.start, end: end, text: line.text, words: words))
        }
        return out
    }
}
