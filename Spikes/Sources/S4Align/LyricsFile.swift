// SPDX-License-Identifier: GPL-3.0-or-later
//
// LRCLIB `lyricsfile` (YAML, version 1.0) için küçük ayrıştırıcı — yalnız backend_schema.md §7.1'deki
// sabit şema. Genel YAML değildir; bilinmeyen anahtarlar yok sayılır. M5'teki ayrıştırıcının prototipi.
//
// lines:
// - text: …            ← satır öğesi (girinti L)
//   start_ms: 5180      ← satır anahtarı (girinti > L)
//   words:
//   - text: 'There''s ' ← kelime öğesi (girinti > L, "- " ile)
//     start_ms: 5180    ← kelime anahtarı (kelime öğesinden derin)

import Foundation

struct LyricsFileWord: Sendable { var text: String; var startMs: Int }
struct LyricsFileLine: Sendable { var text: String; var startMs: Int?; var endMs: Int?; var words: [LyricsFileWord] }
struct LyricsFile: Sendable { var language: String?; var durationMs: Int?; var lines: [LyricsFileLine] }

enum LyricsFileError: Error { case unsupported(String) }

enum LyricsFileParser {
    static func parse(_ source: String) throws -> LyricsFile {
        var file = LyricsFile(language: nil, durationMs: nil, lines: [])
        var section = ""
        var lineIndent: Int?
        var wordIndent: Int?
        for raw in source.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            let indent = line.prefix { $0 == " " }.count
            var body = line.trimmingCharacters(in: .whitespaces)
            let isItem = body.hasPrefix("- ")
            if indent == 0 && !isItem {
                section = String(body.split(separator: ":", maxSplits: 1).first ?? "")
                if section == "version", let v = value(body), v != "1.0" { throw LyricsFileError.unsupported("version \(v)") }
                continue
            }
            if section == "metadata" {
                if body.hasPrefix("language:") { file.language = value(body) }
                if body.hasPrefix("duration_ms:") { file.durationMs = value(body).flatMap(intValue) }
                continue
            }
            guard section == "lines" else { continue }
            if isItem { body.removeFirst(2) }
            let key = String(body.split(separator: ":", maxSplits: 1).first ?? "")

            if isItem && (lineIndent == nil || indent == lineIndent) {
                lineIndent = indent
                wordIndent = nil
                file.lines.append(LyricsFileLine(text: key == "text" ? (value(body) ?? "") : "", startMs: nil, endMs: nil, words: []))
                continue
            }
            guard let li = file.lines.indices.last, let base = lineIndent else { continue }
            if isItem {
                wordIndent = indent
                file.lines[li].words.append(LyricsFileWord(text: key == "text" ? (value(body) ?? "") : "", startMs: -1))
                continue
            }
            if let wordIndent, indent > wordIndent, let wi = file.lines[li].words.indices.last {
                if key == "text" { file.lines[li].words[wi].text = value(body) ?? "" }
                if key == "start_ms", let n = value(body).flatMap(intValue) { file.lines[li].words[wi].startMs = n }
            } else if indent > base {
                if key == "text" { file.lines[li].text = value(body) ?? "" }
                if key == "start_ms" { file.lines[li].startMs = value(body).flatMap(intValue) }
                if key == "end_ms" { file.lines[li].endMs = value(body).flatMap(intValue) }
            }
        }
        return file
    }

    static func intValue(_ s: String) -> Int? { Double(s).map { Int($0.rounded()) } }

    /// `anahtar: değer` satırından değeri çözer: tek tırnak ('' kaçışı), çift tırnak (\" \\ \n) veya düz.
    static func value(_ body: String) -> String? {
        guard let colon = body.firstIndex(of: ":") else { return nil }
        var v = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if v.isEmpty { return nil }
        if v == "[]" { return "" }
        if v.count >= 2, v.hasPrefix("'"), v.hasSuffix("'") {
            v = String(v.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        } else if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\"") {
            v = String(v.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        return v
    }
}
