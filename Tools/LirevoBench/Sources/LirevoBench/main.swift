// SPDX-License-Identifier: GPL-3.0-or-later

// LirevoBench — söz kaynağı isabet raporu.
//
// Girdi: Spikes/Data/s3-corpus.json (dil, popülerlik) + s3-resolved.json (oynatıcı meta verisi taklidi: iTunes'tan
// parça adı, sanatçı, albüm, süre; docs/spikes/S3.md). Her parça için `LRCLIBProvider.lookup` çalışır; adım, sonuç
// türü, puan ve gecikme kaydedilir. Söz metni diske yazılmaz.
//
//   swift run --package-path Tools/LirevoBench -c release LirevoBench lrclib \
//       --corpus Spikes/Data --out Tools/LirevoBench/Results/lrclib-<tarih>.json

import Core
import Foundation
import Lyrics

struct CorpusItem: Decodable { var lang: String; var artist: String; var title: String; var tier: String }
struct ResolvedItem: Decodable {
    var key: String
    var found: Bool
    var trackName: String?
    var artistName: String?
    var albumName: String?
    var duration: Double?
}

enum Outcome: String, Codable { case synced, wordSync, instrumental, plainOnly, none, error }

struct Row: Codable {
    var lang: String
    var tier: String
    var artist: String
    var title: String
    var outcome: Outcome
    var step: String?
    var score: Double?
    var searchCandidates: Int?
    var error: String?
    var latencyMs: Int
}

struct Group: Encodable {
    var total = 0
    var synced = 0
    var rate: Double { total == 0 ? 0 : Double(synced) / Double(total) }
    enum CodingKeys: String, CodingKey { case total, synced, rate }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(total, forKey: .total)
        try c.encode(synced, forKey: .synced)
        try c.encode((rate * 1000).rounded() / 1000, forKey: .rate)
    }
}

struct Report: Encodable {
    let tool = "LirevoBench lrclib"
    var date: String
    var resolvedTracks: Int
    var overall: Group
    var byLanguage: [String: Group]
    var byTier: [String: Group]
    var byStep: [String: Int]
    var outcomes: [String: Int]
    var latencyMs: [String: Int]
    var rows: [Row]
}

/// İstekler arası en az `interval` bekleyen HTTP sarmalayıcı (LRCLIB'e saygılı hız).
actor Pacer {
    private var last = ContinuousClock.now - .seconds(10)
    private let interval: Duration
    init(interval: Duration) { self.interval = interval }
    func wait() async {
        let next = last + interval
        if next > .now { try? await Task.sleep(until: next) }
        last = .now
    }
}

func argument(_ name: String, default value: String) -> String {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return value }
    return args[i + 1]
}

let mode = CommandLine.arguments.dropFirst().first ?? "lrclib"
guard ["lrclib", "timing", "symbols"].contains(mode) else {
    print("Kullanım: LirevoBench lrclib|timing|symbols [--corpus Spikes/Data] [--out dosya.json] [--pause-ms 250] [--limit N]")
    exit(2)
}

let corpusDir = URL(filePath: argument("--corpus", default: "Spikes/Data"))
let corpus = try JSONDecoder().decode([CorpusItem].self, from: Data(contentsOf: corpusDir.appending(path: "s3-corpus.json")))
let resolved = try JSONDecoder().decode([ResolvedItem].self, from: Data(contentsOf: corpusDir.appending(path: "s3-resolved.json")))
let byKey = Dictionary(resolved.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
let limit = Int(argument("--limit", default: "0")) ?? 0
let pacer = Pacer(interval: .milliseconds(Int(argument("--pause-ms", default: "250")) ?? 250))
let session = HTTP.session(userAgent: AppInfo.current.userAgent + " LirevoBench", timeout: 4)
let provider = LRCLIBProvider(fetch: { request in
    await pacer.wait()
    return try await session(request)
}, degradedDuration: 0)

let items = limit > 0 ? Array(corpus.prefix(limit)) : corpus
if mode == "timing" {
    try await runTiming()
    exit(0)
}
if mode == "symbols" {
    try await runSymbols()
    exit(0)
}
var rows: [Row] = []
for (index, item) in items.enumerated() {
    guard let meta = byKey["\(item.lang)|\(item.artist)|\(item.title)"], meta.found,
          let title = meta.trackName, let artist = meta.artistName else { continue }
    let query = TrackQuery(title: title, artist: artist, album: meta.albumName, duration: meta.duration ?? 0, source: "bench")
    var row = Row(lang: item.lang, tier: item.tier, artist: artist, title: title, outcome: .none, latencyMs: 0)
    let start = ContinuousClock.now
    var attempts = 0
    while true {
        do {
            let lookup = try await provider.lookup(query)
            row.step = lookup.step?.rawValue
            row.score = lookup.score.map { ($0 * 1000).rounded() / 1000 }
            row.searchCandidates = lookup.searchCandidates
            if let r = lookup.result {
                row.outcome = r.isInstrumental ? .instrumental : !r.parsed.isSynced ? .plainOnly : r.parsed.hasWordTiming ? .wordSync : .synced
            }
            break
        } catch LyricsProviderError.rateLimited where attempts < 2 {
            attempts += 1
            print("  429: 60 sn bekleniyor")
            try await Task.sleep(for: .seconds(60))
        } catch {
            row.outcome = .error
            row.error = String(describing: error)
            break
        }
    }
    let elapsed = ContinuousClock.now - start
    row.latencyMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    rows.append(row)
    print(String(format: "[%3d/%d] %@ %-12@ %@ — %@", index + 1, items.count, item.lang, row.outcome.rawValue, artist, title))
}

func group(_ rs: [Row]) -> Group {
    Group(total: rs.count, synced: rs.filter { [.synced, .wordSync].contains($0.outcome) }.count)
}

let latencies = rows.map(\.latencyMs).sorted()
func pct(_ p: Double) -> Int { latencies.isEmpty ? 0 : latencies[min(latencies.count - 1, Int(Double(latencies.count - 1) * p))] }
let formatter = ISO8601DateFormatter()
formatter.formatOptions = [.withFullDate]
let report = Report(
    date: formatter.string(from: Date()),
    resolvedTracks: rows.count,
    overall: group(rows),
    byLanguage: Dictionary(grouping: rows, by: \.lang).mapValues(group),
    byTier: Dictionary(grouping: rows, by: \.tier).mapValues(group),
    byStep: Dictionary(grouping: rows.compactMap(\.step), by: { $0 }).mapValues(\.count),
    outcomes: Dictionary(grouping: rows, by: \.outcome.rawValue).mapValues(\.count),
    latencyMs: ["median": pct(0.5), "p95": pct(0.95), "max": latencies.last ?? 0],
    rows: rows)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
let out = URL(filePath: argument("--out", default: "Tools/LirevoBench/Results/lrclib-\(report.date).json"))
try encoder.encode(report).write(to: out)
print(String(format: "\nSenkron: %d/%d (%%%.1f) — rapor: %@", report.overall.synced, report.overall.total,
             report.overall.rate * 100, out.path))
for (lang, g) in report.byLanguage.sorted(by: { $0.key < $1.key }) {
    print(String(format: "  %@: %d/%d (%%%.1f)", lang, g.synced, g.total, g.rate * 100))
}
print("  Adımlar: \(report.byStep.sorted { $0.key < $1.key })")
print("  Sonuçlar: \(report.outcomes.sorted { $0.key < $1.key })")
print("  Gecikme: \(report.latencyMs)")
