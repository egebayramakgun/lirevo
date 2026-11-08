// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S4 çevrimdışı hizalama ve değerlendirme (docs/spikes/S4.md).
//
// Girdi: LRCLIB kaydı (satır zamanları = uygulamanın girdisi, `lyricsfile` kelime zamanları = referans) ve
// isteğe bağlı S4Capture kaydı (onset özellikleri + Spotify konumu).
// Çıktı: kelime başlangıç hatası, `estimated` (WordTimingEstimator) ve `aligned` (OnsetAligner) için.
//
// Kullanım:
//   S4Align --truth-only --out s4-estimated.json            # yalnız tahmin (ses gerekmez)
//   S4Align --capture ~/Desktop/S4 --out s4-results.json    # tahmin + hizalama

import Foundation
import SpikeSupport

// MARK: - Referans parçalar (S3'te hasWordSync)

struct RefTrack: Codable, Sendable { var lang: String; var artist: String; var title: String; var album: String?; var duration: Int? }

let corpusRefs: [RefTrack] = {
    let resolved = (try? JSONDecoder().decode([ResolvedRow].self, from: Data(contentsOf: URL(filePath: "Spikes/Data/s3-resolved.json")))) ?? []
    let results = (try? JSONDecoder().decode(S3Results.self, from: Data(contentsOf: URL(filePath: "Spikes/Data/s3-results.json"))))?.rows ?? []
    return results.filter(\.hasWordSync).compactMap { row in
        guard let q = row.query, q.found else { return nil }
        _ = resolved
        return RefTrack(lang: row.lang, artist: q.artistName ?? row.artist, title: q.trackName ?? row.title, album: q.albumName, duration: q.duration)
    }
}()

struct ResolvedRow: Codable { var key: String }
struct S3Results: Codable {
    struct Row: Codable {
        var lang: String; var artist: String; var title: String; var hasWordSync: Bool
        var query: Query?
    }
    struct Query: Codable { var found: Bool; var trackName: String?; var artistName: String?; var albumName: String?; var duration: Int? }
    var rows: [Row]
}

// MARK: - LRCLIB

struct LRCLIBRecord: Decodable, Sendable {
    var id: Int
    var trackName: String?
    var artistName: String?
    var duration: Double?
    var hasWordSync: Bool?
    var syncedLyrics: String?
    var lyricsfile: String?
}

let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 8
    c.httpAdditionalHeaders = ["User-Agent": "lirevo-spikes/0.1 (+https://github.com/egebayramakgun/lirevo)"]
    return URLSession(configuration: c)
}()

func fetchRecord(artist: String, title: String, album: String?, duration: Int?) async throws -> LRCLIBRecord? {
    var c = URLComponents(string: "https://lrclib.net/api/get")!
    c.queryItems = [URLQueryItem(name: "artist_name", value: artist), URLQueryItem(name: "track_name", value: title)]
    if let album { c.queryItems!.append(URLQueryItem(name: "album_name", value: album)) }
    if let duration { c.queryItems!.append(URLQueryItem(name: "duration", value: String(duration))) }
    let (data, response) = try await session.data(from: c.url!)
    if let r = try? JSONDecoder().decode(LRCLIBRecord.self, from: data), r.hasWordSync == true, (response as? HTTPURLResponse)?.statusCode == 200 {
        return r
    }
    // Kelime zamanlı kayıt get ile gelmediyse aramada kelime zamanlı ve süresi uyan adayı seç.
    var s = URLComponents(string: "https://lrclib.net/api/search")!
    s.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
    let (sdata, _) = try await session.data(from: s.url!)
    let list = (try? JSONDecoder().decode([LRCLIBRecord].self, from: sdata)) ?? []
    return list.first { $0.hasWordSync == true && abs(($0.duration ?? 0) - Double(duration ?? 0)) <= 3 }
}

/// `[mm:ss.xx] metin` satırları → (saniye, metin). Boş satırlar (enstrümantal ara) da zaman sınırı olarak tutulur.
func parseLRC(_ s: String) -> [(time: Double, text: String)] {
    var out: [(Double, String)] = []
    let regex = try! NSRegularExpression(pattern: #"^\[(\d+):(\d+(?:\.\d+)?)\](.*)$"#)
    for line in s.split(separator: "\n") {
        let str = String(line)
        guard let m = regex.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)) else { continue }
        let mm = Double(str[Range(m.range(at: 1), in: str)!])!
        let ss = Double(str[Range(m.range(at: 2), in: str)!])!
        out.append((mm * 60 + ss, String(str[Range(m.range(at: 3), in: str)!]).trimmingCharacters(in: .whitespaces)))
    }
    return out
}

// MARK: - WordTimingEstimator (trd.md §4.2)

enum Syllables {
    static func count(_ word: String, lang: String) -> Double {
        let letters = word.lowercased().filter { $0.isLetter }
        if letters.isEmpty { return 0.5 }
        // CJK: karakter (Hangul hecesi, kana, kanji) sayısı
        let cjk = letters.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }.count
        if cjk > 0 { return Double(cjk + letters.unicodeScalars.count - cjk > cjk ? max(cjk, 1) : cjk) }
        let vowels: Set<Character> = lang == "en"
            ? ["a", "e", "i", "o", "u", "y"]
            : ["a", "e", "i", "o", "u", "á", "é", "í", "ó", "ú", "ü", "ı", "ö", "y"]
        if lang == "en" {
            var groups = 0, prevVowel = false
            for c in letters { let v = vowels.contains(c); if v && !prevVowel { groups += 1 }; prevVowel = v }
            if letters.hasSuffix("e") && !letters.hasSuffix("le") && groups > 1 { groups -= 1 }
            return Double(max(1, groups))
        }
        return Double(max(1, letters.filter { vowels.contains($0) }.count))
    }
}

/// Satır penceresi içinde kelime başlangıçları (saniye).
func estimateWords(_ words: [String], start: Double, end: Double, lang: String) -> [Double] {
    guard !words.isEmpty else { return [] }
    var weights: [Double] = []
    for (i, w) in words.enumerated() {
        var weight = Syllables.count(w, lang: lang)
        if i > 0, let last = words[i - 1].trimmingCharacters(in: .whitespaces).last, ",.;:!?…".contains(last) { weight += 0.5 }
        weights.append(weight)
    }
    let usable = (end - start) * (1 - 0.12)   // satır sonunda %12 nefes payı
    let total = weights.reduce(0, +)
    var t = start, out: [Double] = []
    for w in weights { out.append(t); t += usable * w / total }
    return out
}

// MARK: - Onset tespiti ve hizalama

struct Envelope { var times: [Double]; var values: [Double] }

/// Tepe: komşuluk maksimumu ve yerel ortalama + delta × yerel std üstü; aralarında en az 60 ms.
func pickOnsets(_ env: Envelope, delta: Double) -> [Double] {
    let v = env.values, n = v.count
    var out: [Double] = []
    var lastT = -1.0
    for i in 0..<n {
        let a = max(0, i - 3), b = min(n - 1, i + 3)
        guard v[i] == v[a...b].max() else { continue }
        let wa = max(0, i - 20), wb = min(n - 1, i + 10)
        let window = v[wa...wb]
        let mean = window.reduce(0, +) / Double(window.count)
        let sd = (window.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(window.count)).squareRoot()
        guard v[i] > mean + delta * sd else { continue }
        if env.times[i] - lastT < 0.06 { continue }
        out.append(env.times[i]); lastT = env.times[i]
    }
    return out
}

/// Monoton DP: tahminleri ±tolerans içindeki onset'lere sıra korunarak eşler. Eşleşmeyen kelime, eşleşen
/// komşuları arasında tahmin oranlarıyla yeniden dağıtılır. Eşleşme oranı < minRatio ise tahmin kalır.
func align(estimates: [Double], onsets: [Double], start: Double, end: Double, tolerance: Double = 0.12, minRatio: Double = 0.4) -> (times: [Double], matched: Int) {
    let k = estimates.count, m = onsets.count
    guard k > 0, m > 0 else { return (estimates, 0) }
    let skip = tolerance   // eşleşmeme cezası
    var cost = [[Double]](repeating: [Double](repeating: .infinity, count: m + 1), count: k + 1)
    var choice = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: k + 1)  // 0 kelime atla, 1 onset atla, 2 eşle
    cost[0] = [Double](repeating: 0, count: m + 1)
    for i in 1...k {
        cost[i][0] = Double(i) * skip
        for j in 1...m {
            var best = cost[i - 1][j] + skip, c = 0
            if cost[i][j - 1] < best { best = cost[i][j - 1]; c = 1 }
            let d = abs(estimates[i - 1] - onsets[j - 1])
            if d <= tolerance, cost[i - 1][j - 1] + d < best { best = cost[i - 1][j - 1] + d; c = 2 }
            cost[i][j] = best; choice[i][j] = c
        }
    }
    var result = [Double?](repeating: nil, count: k)
    var i = k, j = m
    while i > 0 && j > 0 {
        switch choice[i][j] {
        case 2: result[i - 1] = onsets[j - 1]; i -= 1; j -= 1
        case 1: j -= 1
        default: i -= 1
        }
    }
    let matched = result.compactMap { $0 }.count
    guard Double(matched) / Double(k) >= minRatio else { return (estimates, matched) }
    // Eşleşmeyenleri komşu sabitler arasında yeniden ölçekle.
    var times = estimates
    var anchors: [(Int, Double)] = [(-1, start)]
    for (idx, r) in result.enumerated() { if let r { anchors.append((idx, r)) } }
    anchors.append((k, end * 1.0))
    for (a, b) in zip(anchors, anchors.dropFirst()) {
        let (ia, ta) = a, (ib, tb) = b
        guard ib - ia > 1 else { if ia >= 0 { times[ia] = ta }; continue }
        if ia >= 0 { times[ia] = ta }
        let ea = ia >= 0 ? estimates[ia] : start
        let eb = ib < k ? estimates[ib] : end
        for x in (ia + 1)..<ib {
            let f = eb > ea ? (estimates[x] - ea) / (eb - ea) : 0
            times[x] = ta + f * (tb - ta)
        }
    }
    return (times, matched)
}

// MARK: - Kayıt okuma

struct CaptureMeta: Codable {
    struct Track: Codable { var id: String; var name: String; var artist: String; var album: String; var durationMs: Double }
    struct Position: Codable { var t: Double; var position: Double; var playing: Bool; var trackID: String }
    var tracks: [Track]
    var positions: [Position]
    var hopSeconds: Double
}

struct Frame { var t: Double; var fluxVocal: Double; var fluxFull: Double; var rms: Double }

func loadFeatures(_ url: URL) throws -> [Frame] {
    let data = try Data(contentsOf: url)
    let stride = 8 + 4 * 11
    var out: [Frame] = []
    out.reserveCapacity(data.count / stride)
    data.withUnsafeBytes { raw in
        var o = 0
        while o + stride <= raw.count {
            let t = raw.loadUnaligned(fromByteOffset: o, as: Double.self)
            let fv = raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self)
            let ff = raw.loadUnaligned(fromByteOffset: o + 12, as: Float.self)
            let r = raw.loadUnaligned(fromByteOffset: o + 16, as: Float.self)
            out.append(Frame(t: t, fluxVocal: Double(fv), fluxFull: Double(ff), rms: Double(r)))
            o += stride
        }
    }
    return out
}

/// Bir parçanın özellik karelerini şarkı zamanına taşır. Yalnız çalarken, 0,5 sn'den taze konum örneği varken
/// ve iki ardışık örnek arasında seek yokken (sapma ≤ 300 ms).
func envelope(for trackID: String, meta: CaptureMeta, frames: [Frame], useVocal: Bool, offset: Double) -> Envelope {
    let samples = meta.positions.filter { $0.trackID == trackID && $0.playing }.sorted { $0.t < $1.t }
    guard samples.count > 2 else { return Envelope(times: [], values: []) }
    var times: [Double] = [], values: [Double] = []
    var si = 0
    for f in frames where f.t >= samples.first!.t && f.t <= samples.last!.t {
        while si + 1 < samples.count && samples[si + 1].t <= f.t { si += 1 }
        let s = samples[si]
        guard f.t - s.t <= 0.5, si + 1 < samples.count else { continue }
        let n = samples[si + 1]
        let predicted = s.position + (n.t - s.t)
        guard abs(predicted - n.position) <= 0.3 else { continue }
        times.append(s.position + (f.t - s.t) + offset)
        values.append(useVocal ? f.fluxVocal : f.fluxFull)
    }
    return Envelope(times: times, values: values)
}

// MARK: - Değerlendirme

struct TrackResult: Codable {
    var lang: String
    var artist: String
    var title: String
    var words: Int
    var evaluatedWords: Int
    var capturedSeconds: Double?
    var estimatedError: Stats
    var alignedError: Stats?
    var estimatedErrorNonFirst: Stats
    var alignedErrorNonFirst: Stats?
    var matchRatio: Double?
    var note: String?
}

struct Summary: Codable {
    var spike = "M0-S4"
    var environment = EnvironmentInfo.current()
    var mode: String
    var onsetFeature: String
    var delta: Double
    var offsetSeconds: Double
    var estimated: Stats
    var aligned: Stats?
    var estimatedNonFirst: Stats
    var alignedNonFirst: Stats?
    var offsetSweep: [String: Double]?
    var tracks: [TrackResult]
}

let arguments = Arguments()
let truthOnly = arguments.flag("--truth-only")
let capturePath = arguments.string("--capture").map { ($0 as NSString).expandingTildeInPath }
let delta = arguments.double("--delta", default: 1.0)
let useVocal = arguments.string("--feature") != "full"
let fixedOffset = arguments.string("--offset").flatMap(Double.init)

struct Prepared: Sendable {
    var ref: RefTrack
    var lines: [(start: Double, end: Double, words: [String], truth: [Double])]
    var captureID: String?
}

func normalize(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
}

var meta: CaptureMeta?
var frames: [Frame] = []
if let capturePath {
    let dir = URL(filePath: capturePath)
    meta = try JSONDecoder().decode(CaptureMeta.self, from: Data(contentsOf: dir.appending(path: "capture.json")))
    frames = try loadFeatures(dir.appending(path: "features.bin"))
    log("Kayıt: \(frames.count) özellik karesi, \(meta!.tracks.count) parça, \(meta!.positions.count) konum örneği")
}

// Hangi parçalar? Kayıt varsa kayıttakiler (referans listesinden eşleşenler), yoksa tüm referans listesi.
var targets: [(RefTrack, String?)] = []
if let meta {
    for t in meta.tracks {
        let ref = corpusRefs.first { normalize($0.title) == normalize(t.name) || normalize(t.name).hasPrefix(normalize($0.title)) }
        let lang = ref?.lang ?? "en"
        targets.append((RefTrack(lang: lang, artist: t.artist, title: t.name, album: t.album, duration: Int((t.durationMs / 1000).rounded())), t.id))
    }
} else {
    targets = corpusRefs.map { ($0, nil) }
}

var prepared: [Prepared] = []
for (ref, cid) in targets {
    do {
        guard let rec = try await fetchRecord(artist: ref.artist, title: ref.title, album: ref.album, duration: ref.duration),
              let synced = rec.syncedLyrics, let lf = rec.lyricsfile else {
            log("!! kelime zamanlı kayıt yok: \(ref.artist) — \(ref.title)")
            continue
        }
        let file = try LyricsFileParser.parse(lf)
        let lrc = parseLRC(synced)
        // syncedLyrics satır zamanları (uygulamanın girdisi) ↔ lyricsfile satırları (referans kelimeler).
        // Metinler küçük farklar içerebildiği için eşleme zamana göre: satır başlangıcı ±1,5 sn içindeki en yakın
        // lyricsfile satırı; satırın start_ms'i yoksa ilk kelimesininki.
        let fileLines = file.lines.filter { !$0.words.isEmpty }
        func fileStart(_ l: LyricsFileLine) -> Double { Double(l.startMs ?? l.words.first?.startMs ?? -1) / 1000 }
        var lines: [(Double, Double, [String], [Double])] = []
        var used = Set<Int>()
        for (idx, l) in lrc.enumerated() where !l.text.isEmpty {
            let candidates = fileLines.indices.filter { !used.contains($0) && abs(fileStart(fileLines[$0]) - l.time) <= 1.5 }
            guard let fi = candidates.min(by: { abs(fileStart(fileLines[$0]) - l.time) < abs(fileStart(fileLines[$1]) - l.time) })
            else { continue }
            used.insert(fi)
            let end = idx + 1 < lrc.count ? lrc[idx + 1].time : l.time + min(8, 0.45 * Double(fileLines[fi].words.count) * 1.5)
            let words = fileLines[fi].words
            lines.append((l.time, end, words.map(\.text), words.map { Double($0.startMs) / 1000 }))
        }
        if lines.isEmpty { log("!! satır eşlenemedi (lyricsfile satır sayısı \(file.lines.count), kelimeli \(fileLines.count))") }
        let lang = file.language ?? ref.lang
        prepared.append(Prepared(ref: RefTrack(lang: lang, artist: ref.artist, title: ref.title, album: ref.album, duration: ref.duration),
                                 lines: lines, captureID: cid))
        log("Hazır: \(ref.artist) — \(ref.title): \(lines.count) satır, \(lines.map(\.2.count).reduce(0, +)) kelime")
    } catch {
        log("!! \(ref.artist) — \(ref.title): \(error)")
    }
    try await Task.sleep(for: .milliseconds(300))
}

@MainActor func evaluate(offset: Double, delta: Double) -> (Summary, [Double], [Double]) {
    var trackResults: [TrackResult] = []
    var allEst: [Double] = [], allAli: [Double] = [], allEstNF: [Double] = [], allAliNF: [Double] = []
    for p in prepared {
        var est: [Double] = [], ali: [Double] = [], estNF: [Double] = [], aliNF: [Double] = []
        var matched = 0, total = 0
        var env: Envelope?
        var onsets: [Double] = []
        var coveredRange: ClosedRange<Double>?
        if let meta, let cid = p.captureID {
            let e = envelope(for: cid, meta: meta, frames: frames, useVocal: useVocal, offset: offset)
            env = e
            onsets = pickOnsets(e, delta: delta)
            if let a = e.times.first, let b = e.times.last { coveredRange = a...b }
        }
        for line in p.lines {
            // Yalnız kayıt kapsamındaki satırlar (kayıt varsa).
            if let r = coveredRange, !(r.contains(line.start) && r.contains(line.end)) { continue }
            if env != nil && coveredRange == nil { continue }
            let e = estimateWords(line.words, start: line.start, end: line.end, lang: p.ref.lang)
            var a = e
            if env != nil {
                let inWindow = onsets.filter { $0 >= line.start - 0.12 && $0 < line.end }
                let r = align(estimates: e, onsets: inWindow, start: line.start, end: line.end)
                a = r.times; matched += r.matched
            }
            for (i, truth) in line.truth.enumerated() where truth >= 0 {
                total += 1
                est.append(abs(e[i] - truth)); ali.append(abs(a[i] - truth))
                if i > 0 { estNF.append(abs(e[i] - truth)); aliNF.append(abs(a[i] - truth)) }
            }
        }
        allEst += est; allAli += ali; allEstNF += estNF; allAliNF += aliNF
        trackResults.append(TrackResult(
            lang: p.ref.lang, artist: p.ref.artist, title: p.ref.title, words: p.lines.map(\.words.count).reduce(0, +),
            evaluatedWords: total, capturedSeconds: coveredRange.map { $0.upperBound - $0.lowerBound },
            estimatedError: Stats(est), alignedError: env == nil ? nil : Stats(ali),
            estimatedErrorNonFirst: Stats(estNF), alignedErrorNonFirst: env == nil ? nil : Stats(aliNF),
            matchRatio: total > 0 && env != nil ? Double(matched) / Double(total) : nil,
            note: env != nil && coveredRange == nil ? "kayıtta bu parçanın çalınan bölümü yok" : nil))
    }
    let hasCapture = meta != nil
    let summary = Summary(
        mode: hasCapture ? "aligned" : "estimated", onsetFeature: useVocal ? "fluxVocal (300–3400 Hz)" : "fluxFull",
        delta: delta, offsetSeconds: offset,
        estimated: Stats(allEst), aligned: hasCapture ? Stats(allAli) : nil,
        estimatedNonFirst: Stats(allEstNF), alignedNonFirst: hasCapture ? Stats(allAliNF) : nil,
        offsetSweep: nil, tracks: trackResults)
    return (summary, allAli, allEst)
}

var summary: Summary
if meta != nil, fixedOffset == nil {
    // Sabit gecikme taraması (tap ↔ oynatıcı konumu). Kalibrasyon sabitidir; rapor ham (0) ve en iyi değeri verir.
    var sweep: [String: Double] = [:]
    var best = (0.0, Double.infinity)
    for ms in stride(from: -200, through: 200, by: 10) {
        let (s, _, _) = evaluate(offset: Double(ms) / 1000, delta: delta)
        let med = s.alignedNonFirst?.median ?? .infinity
        sweep["\(ms)"] = med
        if med < best.1 { best = (Double(ms) / 1000, med) }
    }
    summary = evaluate(offset: best.0, delta: delta).0
    summary.offsetSweep = sweep
    log(String(format: "En iyi sabit gecikme: %+.0f ms (ham 0 ms medyanı: %.0f ms)", best.0 * 1000, (sweep["0"] ?? 0) * 1000))
} else {
    summary = evaluate(offset: fixedOffset ?? 0, delta: delta).0
}

Report.write(summary, to: arguments.string("--out"))
func ms(_ s: Stats?) -> String { s.map { String(format: "medyan %.0f ms, p95 %.0f ms (n=%d)", ($0.median ?? 0) * 1000, ($0.p95 ?? 0) * 1000, $0.count) } ?? "—" }
log("estimated: \(ms(summary.estimated)); ilk kelime hariç: \(ms(summary.estimatedNonFirst))")
if summary.aligned != nil { log("aligned:   \(ms(summary.aligned)); ilk kelime hariç: \(ms(summary.alignedNonFirst))") }
for t in summary.tracks {
    log(String(format: "  %@ %@ — %@: est %.0f / ali %@ ms, eşleşme %@", t.lang, t.artist, t.title,
               (t.estimatedErrorNonFirst.median ?? 0) * 1000,
               t.alignedErrorNonFirst?.median.map { String(format: "%.0f", $0 * 1000) } ?? "—",
               t.matchRatio.map { String(format: "%%%.0f", $0 * 100) } ?? "—"))
}
_ = truthOnly
