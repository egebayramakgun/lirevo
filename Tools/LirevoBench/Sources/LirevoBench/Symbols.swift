// SPDX-License-Identifier: GPL-3.0-or-later

// LirevoBench symbols — kelime → simge eşleme kapsamı (M5-T13 kabul ölçütü "eşleme kapsamı raporu").
//
// Korpustaki parçaların sözleri LRCLIB'den alınır, `SymbolMapper` (gerçek tohum sözlük + gömme genişletmesi) her
// satırın kelimelerine uygulanır. Yalnız sayılar ve kavram kimlikleri (tohum kelimeleri) kaydedilir; söz metni diske
// yazılmaz.
//
//   swift run --package-path Tools/LirevoBench -c release LirevoBench symbols --out Tools/LirevoBench/Results/symbols-<tarih>.json

import Core
import Foundation
import Language
import Lyrics

struct SymbolCoverage: Encodable {
    var tracks = 0
    var lines = 0
    var linesWithIcon = 0
    var words = 0
    var wordsWithIcon = 0
    var bySource: [String: Int] = [:]
    var lineRate: Double { lines == 0 ? 0 : (Double(linesWithIcon) / Double(lines) * 1000).rounded() / 1000 }
    var wordRate: Double { words == 0 ? 0 : (Double(wordsWithIcon) / Double(words) * 10000).rounded() / 10000 }

    enum CodingKeys: String, CodingKey { case tracks, lines, linesWithIcon, words, wordsWithIcon, bySource, lineRate, wordRate }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tracks, forKey: .tracks); try c.encode(lines, forKey: .lines)
        try c.encode(linesWithIcon, forKey: .linesWithIcon); try c.encode(words, forKey: .words)
        try c.encode(wordsWithIcon, forKey: .wordsWithIcon); try c.encode(bySource, forKey: .bySource)
        try c.encode(lineRate, forKey: .lineRate); try c.encode(wordRate, forKey: .wordRate)
    }
}

struct SymbolReport: Encodable {
    let tool = "LirevoBench symbols"
    var date: String
    var seedWords: Int
    var embedding: Bool
    var overall: SymbolCoverage
    var byLanguage: [String: SymbolCoverage]
    /// En sık eşleşen kavramlar (tohum kelimesi → sayı), dile göre ilk 15.
    var topConcepts: [String: [String: Int]]
}

func runSymbols() async throws {
    let mapper = SymbolMapper(database: nil)
    var overall = SymbolCoverage()
    var byLanguage: [String: SymbolCoverage] = [:]
    var concepts: [String: [String: Int]] = [:]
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
        guard var result = lookup?.result, result.parsed.isSynced else { continue }
        result.language = result.language ?? item.lang
        guard let doc = LyricsDocumentBuilder.build(result, trackID: query.trackID, trackDuration: query.duration),
              !doc.isInstrumental else { continue }
        let matches = await mapper.matches(for: doc)
        var track = SymbolCoverage(tracks: 1)
        for row in matches where !row.isEmpty {
            track.lines += 1
            track.words += row.count
            let hits = row.compactMap { $0 }
            track.wordsWithIcon += hits.count
            if !hits.isEmpty { track.linesWithIcon += 1 }
            for hit in hits {
                track.bySource[hit.source.rawValue, default: 0] += 1
                concepts[item.lang, default: [:]][hit.concept, default: 0] += 1
            }
        }
        func merge(_ a: inout SymbolCoverage, _ b: SymbolCoverage) {
            a.tracks += b.tracks; a.lines += b.lines; a.linesWithIcon += b.linesWithIcon
            a.words += b.words; a.wordsWithIcon += b.wordsWithIcon
            a.bySource.merge(b.bySource, uniquingKeysWith: +)
        }
        merge(&overall, track)
        merge(&byLanguage[item.lang, default: SymbolCoverage()], track)
        print(String(format: "[%3d/%d] %@ satır %%%.0f, kelime %%%.1f", index + 1, items.count, item.lang,
                     track.lineRate * 100, track.wordRate * 100))
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    let top = concepts.mapValues { counts in
        Dictionary(uniqueKeysWithValues: counts.sorted { $0.value > $1.value }.prefix(15).map { ($0.key, $0.value) })
    }
    let report = SymbolReport(date: formatter.string(from: Date()), seedWords: mapper.seedWordCount,
                              embedding: mapper.usesEmbedding, overall: overall, byLanguage: byLanguage, topConcepts: top)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let out = URL(filePath: argument("--out", default: "Tools/LirevoBench/Results/symbols-\(report.date).json"))
    try encoder.encode(report).write(to: out)
    print(String(format: "\nSatırların %%%.1f'inde en az bir simge, kelimelerin %%%.2f'si (%d parça) — rapor: %@",
                 overall.lineRate * 100, overall.wordRate * 100, overall.tracks, out.path))
    for (lang, c) in byLanguage.sorted(by: { $0.key < $1.key }) {
        print(String(format: "  %@: satır %%%.1f, kelime %%%.2f, kaynak %@ (%d parça)", lang, c.lineRate * 100, c.wordRate * 100,
                     c.bySource.sorted { $0.key < $1.key }.description, c.tracks))
    }
}
