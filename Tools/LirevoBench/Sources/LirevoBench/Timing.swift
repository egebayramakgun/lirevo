// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Lyrics

// `LirevoBench timing`: kelime zamanı tahmincisinin hatası (docs/spikes/S4.md yöntemi, ses yok).
// Kelime zamanlı LRCLIB kayıtlarında (lyricsfile) satır zamanları girdi, kaynaktaki kelime başlangıçları referanstır.
// Satırın kelime zamanları silinir, `LyricsDocumentBuilder` (satır bitişi = sonraki satır) ile yeniden tahmin edilir.
// Karşılaştırma: aynı veride S4 spike'ının kuralı (ünlü sayımı, tokenlar boşlukla). Söz metni diske yazılmaz.

struct TimingTrack: Encodable {
    var lang: String
    var artist: String
    var title: String
    var words: Int
    var medianMs: Int
    var baselineMedianMs: Int
}

struct Stats: Encodable {
    var count: Int
    var medianMs: Int
    var p95Ms: Int
    init(_ errors: [Double]) {
        let s = errors.sorted()
        count = s.count
        medianMs = s.isEmpty ? 0 : Int((s[s.count / 2] * 1000).rounded())
        p95Ms = s.isEmpty ? 0 : Int((s[Int(Double(s.count - 1) * 0.95)] * 1000).rounded())
    }
}

struct TimingReport: Encodable {
    let tool = "LirevoBench timing"
    var date: String
    var tracks: Int
    /// İlk kelime hariç (satır zamanından zaten bilinir; S4 metriği).
    var estimatedNonFirst: Stats
    var baselineNonFirst: Stats
    var byLanguage: [String: [String: Stats]]
    var rows: [TimingTrack]
}

/// S4 spike'ının tahmini (taban çizgisi): ünlü sayımı, boşlukla token, aynı nefes ve noktalama kuralları.
func baselineStarts(_ words: [String], start: Double, end: Double, lang: String) -> [Double] {
    func count(_ word: String) -> Double {
        let letters = word.lowercased().filter(\.isLetter)
        if letters.isEmpty { return 0.5 }
        let cjk = letters.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }.count
        if cjk > 0 { return Double(max(cjk, 1)) }
        let vowels: Set<Character> = lang == "en" ? ["a", "e", "i", "o", "u", "y"] : ["a", "e", "i", "o", "u", "á", "é", "í", "ó", "ú", "ü", "ı", "ö", "y"]
        if lang == "en" {
            var groups = 0, prev = false
            for c in letters { let v = vowels.contains(c); if v && !prev { groups += 1 }; prev = v }
            if letters.hasSuffix("e") && !letters.hasSuffix("le") && groups > 1 { groups -= 1 }
            return Double(max(1, groups))
        }
        return Double(max(1, letters.filter { vowels.contains($0) }.count))
    }
    var weights: [Double] = []
    for (i, w) in words.enumerated() {
        var weight = count(w)
        if i > 0, let last = words[i - 1].last, ",.;:!?…".contains(last) { weight += 0.5 }
        weights.append(weight)
    }
    let usable = (end - start) * 0.88, total = weights.reduce(0, +)
    var t = start, out: [Double] = []
    for w in weights { out.append(t); t += usable * w / total }
    return out
}

func runTiming() async throws {
    var rows: [TimingTrack] = []
    var all: [Double] = [], allBase: [Double] = []
    var byLang: [String: ([Double], [Double])] = [:]
    for (index, item) in items.enumerated() {
        guard let meta = byKey["\(item.lang)|\(item.artist)|\(item.title)"], meta.found,
              let title = meta.trackName, let artist = meta.artistName else { continue }
        let query = TrackQuery(title: title, artist: artist, album: meta.albumName, duration: meta.duration ?? 0, source: "bench")
        var lookup: LRCLIBProvider.Lookup?
        for attempt in 0..<3 {
            do { lookup = try await provider.lookup(query); break } catch LyricsProviderError.rateLimited where attempt < 2 {
                print("  429: 60 sn bekleniyor"); try await Task.sleep(for: .seconds(60))
            } catch { break }
        }
        guard let result = lookup?.result, result.parsed.format == .lyricsfile else { continue }
        // Girdi: yalnız satır zamanları (LRC gibi: bitiş yok, sonraki satır bitirir).
        var stripped = result.parsed
        stripped.format = .lrc
        stripped.lines = stripped.lines.map { ParsedLine(start: $0.start, text: $0.text) }
        var input = result
        input.parsed = stripped
        let language = result.language ?? item.lang
        input.language = language
        guard let doc = LyricsDocumentBuilder.build(input, trackID: query.trackID, trackDuration: query.duration) else { continue }

        var errs: [Double] = [], base: [Double] = []
        let truthLines = result.parsed.lines.filter { !$0.text.isEmpty }
        for (line, truth) in zip(doc.lines, truthLines) where !truth.words.isEmpty {
            let truthWords = truth.words
            // Tahmin tokenları kaynağın kelimeleriyle aynı sayıda olmalı (CJK karakter bölmesinde değil): eşleşmezse
            // kaynak kelimelerini girdi alıp yeniden tahmin et.
            let estimated: [Double]
            if line.words.count == truthWords.count {
                estimated = line.words.map(\.start)
            } else {
                estimated = WordTimingEstimator.estimate(truthWords.map(\.text), start: line.start, end: line.end, language: language).map(\.start)
            }
            let baseline = baselineStarts(truthWords.map(\.text), start: line.start, end: line.end, lang: item.lang)
            for i in truthWords.indices.dropFirst() {
                errs.append(abs(estimated[i] - truthWords[i].start))
                base.append(abs(baseline[i] - truthWords[i].start))
            }
        }
        guard !errs.isEmpty else { continue }
        all += errs; allBase += base
        byLang[item.lang, default: ([], [])].0 += errs
        byLang[item.lang, default: ([], [])].1 += base
        let s = Stats(errs), b = Stats(base)
        rows.append(TimingTrack(lang: item.lang, artist: artist, title: title, words: errs.count, medianMs: s.medianMs, baselineMedianMs: b.medianMs))
        print(String(format: "[%3d/%d] %@ %5d ms (taban %5d) %@ — %@", index + 1, items.count, item.lang, s.medianMs, b.medianMs, artist, title))
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    let report = TimingReport(
        date: formatter.string(from: Date()), tracks: rows.count, estimatedNonFirst: Stats(all), baselineNonFirst: Stats(allBase),
        byLanguage: byLang.mapValues { ["estimated": Stats($0.0), "baseline": Stats($0.1)] }, rows: rows)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let out = URL(filePath: argument("--out", default: "Tools/LirevoBench/Results/timing-\(report.date).json"))
    try encoder.encode(report).write(to: out)
    print("\nTahmin (ilk kelime hariç): medyan \(report.estimatedNonFirst.medianMs) ms, p95 \(report.estimatedNonFirst.p95Ms) ms, \(report.estimatedNonFirst.count) kelime, \(report.tracks) parça")
    print("Taban (S4 kuralı):         medyan \(report.baselineNonFirst.medianMs) ms, p95 \(report.baselineNonFirst.p95Ms) ms")
    for (lang, v) in report.byLanguage.sorted(by: { $0.key < $1.key }) {
        print("  \(lang): tahmin \(v["estimated"]!.medianMs) ms, taban \(v["baseline"]!.medianMs) ms (\(v["estimated"]!.count) kelime)")
    }
    print("Rapor: \(out.path)")
}
