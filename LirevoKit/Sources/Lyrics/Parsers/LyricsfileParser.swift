// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// LRCLIB `lyricsfile` (docs/backend_schema.md §7.1, docs/spikes/S3.md): sabit şemalı YAML.
///
/// ```yaml
/// version: '1.0'
/// metadata:
///   title: …
///   language: en
///   instrumental: false
/// lines:
/// - text: …
///   start_ms: 5180
///   end_ms: 9412
///   words:            # kelime zamanı yoksa []
///   - text: 'Word '
///     start_ms: 5180
/// plain: |
///   …
/// ```
/// Kelimelerin `end_ms`'i yoktur: bir sonraki kelimenin başlangıcı, son kelimede satır sonu kullanılır.
/// Bağımlılık yok: yalnız bu şemanın kullandığı YAML alt kümesi (`MiniYAML`).
public enum LyricsfileParser {
    public static func parse(_ text: String) throws -> ParsedLyrics {
        guard !text.allSatisfy(\.isWhitespace) else { throw LyricsParseError.empty }
        let root: MiniYAML.Value
        do {
            root = try MiniYAML.parse(text)
        } catch let error as MiniYAML.Error {
            throw LyricsParseError.malformed("yaml: \(error)")
        }
        guard case let .mapping(top) = root, case let .sequence(items)? = top["lines"] else {
            throw LyricsParseError.malformed("lines yok")
        }
        var metadata: [String: String] = [:]
        if case let .mapping(meta)? = top["metadata"] {
            for (key, value) in meta { if let s = value.scalar { metadata[key.lowercased()] = s } }
        }
        if let version = top["version"]?.scalar { metadata["version"] = version }

        var lines: [ParsedLine] = []
        for item in items {
            guard case let .mapping(line) = item else { throw LyricsParseError.malformed("satır eşleme değil") }
            guard let start = line["start_ms"]?.milliseconds else { continue }
            let end = line["end_ms"]?.milliseconds
            var words: [ParsedWord] = []
            if case let .sequence(rawWords)? = line["words"] {
                for rawWord in rawWords {
                    guard case let .mapping(word) = rawWord, let wordStart = word["start_ms"]?.milliseconds,
                          let wordText = word["text"]?.scalar else { continue }
                    let trimmed = wordText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    words.append(ParsedWord(text: trimmed, start: wordStart, end: word["end_ms"]?.milliseconds))
                }
            }
            for i in words.indices where words[i].end == nil {
                words[i].end = i + 1 < words.count ? words[i + 1].start : end
            }
            lines.append(ParsedLine(start: start, end: end, text: (line["text"]?.scalar ?? "").collapsingWhitespace, words: words))
        }
        guard !lines.isEmpty else { throw LyricsParseError.noTimedLines }
        lines.sort { $0.start < $1.start }
        return ParsedLyrics(format: .lyricsfile, lines: lines, metadata: metadata)
    }
}

/// Blok eşleme/dizi, düz/tek/çift tırnaklı skaler, blok skaler (`|`, `>`), boş akış (`[]`, `{}`) ve basit akış
/// eşlemesi (`{ a: 1, b: 2 }`). Çapalar, etiketler, çok belgeli dosyalar desteklenmez.
enum MiniYAML {
    indirect enum Value: Equatable {
        case scalar(String)
        case null
        case mapping([String: Value])
        case sequence([Value])

        var scalar: String? { if case let .scalar(s) = self { s } else { nil } }

        var milliseconds: TimeInterval? {
            guard let s = scalar, let ms = Double(s), ms.isFinite, ms >= 0 else { return nil }
            return ms / 1000
        }
    }

    enum Error: Swift.Error, Equatable {
        case unexpected(line: Int, String)
        case unterminatedQuote(line: Int)
    }

    private struct Line {
        let number: Int
        let indent: Int
        let content: Substring
    }

    static func parse(_ text: String) throws -> Value {
        let all = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var lines: [Line] = []
        for (i, raw) in all.enumerated() {
            let indent = raw.prefix { $0 == " " }.count
            let content = raw.dropFirst(indent)
            lines.append(Line(number: i + 1, indent: indent, content: content))
        }
        var cursor = 0
        skipBlank(lines, &cursor)
        guard cursor < lines.count else { return .null }
        let value = try parseBlock(lines, &cursor, indent: lines[cursor].indent)
        skipBlank(lines, &cursor)
        if cursor < lines.count { throw Error.unexpected(line: lines[cursor].number, "fazla içerik") }
        return value
    }

    private static func isBlank(_ line: Line) -> Bool {
        line.content.allSatisfy(\.isWhitespace) || line.content.hasPrefix("#")
    }

    private static func skipBlank(_ lines: [Line], _ cursor: inout Int) {
        while cursor < lines.count, isBlank(lines[cursor]) { cursor += 1 }
    }

    private static func parseBlock(_ lines: [Line], _ cursor: inout Int, indent: Int) throws -> Value {
        skipBlank(lines, &cursor)
        guard cursor < lines.count else { return .null }
        if lines[cursor].content.hasPrefix("- ") || lines[cursor].content == "-" {
            return try parseSequence(lines, &cursor, indent: indent)
        }
        return try parseMapping(lines, &cursor, indent: indent, firstInline: nil)
    }

    private static func parseSequence(_ lines: [Line], _ cursor: inout Int, indent: Int) throws -> Value {
        var items: [Value] = []
        while true {
            skipBlank(lines, &cursor)
            guard cursor < lines.count, lines[cursor].indent == indent,
                  lines[cursor].content.hasPrefix("- ") || lines[cursor].content == "-" else { break }
            let line = lines[cursor]
            let rest = line.content.dropFirst(1).drop { $0 == " " }
            let itemIndent = indent + (line.content.count - rest.count)
            if rest.isEmpty {
                cursor += 1
                items.append(try parseBlock(lines, &cursor, indent: nextIndent(lines, cursor) ?? itemIndent))
            } else if splitKey(rest) != nil {
                // "- key: value": aynı öğede devam eden anahtarlar itemIndent'te.
                items.append(try parseMapping(lines, &cursor, indent: itemIndent, firstInline: rest))
            } else {
                cursor += 1
                items.append(try scalarValue(rest, line: line.number, lines: lines, cursor: &cursor, parentIndent: indent))
            }
        }
        return .sequence(items)
    }

    private static func nextIndent(_ lines: [Line], _ cursor: Int) -> Int? {
        var c = cursor
        skipBlank(lines, &c)
        return c < lines.count ? lines[c].indent : nil
    }

    /// `firstInline`: dizi öğesinin "- " sonrası ilk "key: value" parçası (imleç o satırda).
    private static func parseMapping(_ lines: [Line], _ cursor: inout Int, indent: Int, firstInline: Substring?) throws -> Value {
        var map: [String: Value] = [:]
        var pending = firstInline
        while true {
            let content: Substring
            let number: Int
            if let inline = pending {
                content = inline
                number = lines[cursor].number
                pending = nil
            } else {
                skipBlank(lines, &cursor)
                guard cursor < lines.count, lines[cursor].indent == indent else { break }
                content = lines[cursor].content
                number = lines[cursor].number
                if content.hasPrefix("- ") { break }
            }
            guard let (key, rest) = splitKey(content) else { throw Error.unexpected(line: number, "anahtar bekleniyordu") }
            cursor += 1
            if rest.isEmpty {
                // Değer alt blokta (daha girintili) ya da aynı girintide dizi ("key:\n- a").
                if let next = nextIndent(lines, cursor), next > indent ||
                    (next == indent && lines[firstNonBlank(lines, cursor)].content.hasPrefix("- ")) {
                    map[key] = try parseBlock(lines, &cursor, indent: next)
                } else {
                    map[key] = .null
                }
            } else {
                map[key] = try scalarValue(rest, line: number, lines: lines, cursor: &cursor, parentIndent: indent)
            }
        }
        return .mapping(map)
    }

    private static func firstNonBlank(_ lines: [Line], _ cursor: Int) -> Int {
        var c = cursor
        skipBlank(lines, &c)
        return c
    }

    /// "key: rest" (anahtar tırnaksız ya da tek tırnaklı). Değer yoksa rest boş.
    private static func splitKey(_ content: Substring) -> (String, Substring)? {
        var key: String
        var rest: Substring
        if content.first == "'" || content.first == "\"" {
            guard let (k, after) = try? quoted(content), after.first == ":" else { return nil }
            key = k
            rest = after.dropFirst()
        } else {
            guard let colon = content.firstIndex(where: { $0 == ":" }) else { return nil }
            let after = content[content.index(after: colon)...]
            guard after.isEmpty || after.first == " " else { return nil }
            key = String(content[..<colon]).trimmingCharacters(in: .whitespaces)
            rest = after
            guard !key.isEmpty else { return nil }
        }
        rest = rest.drop { $0 == " " }
        if rest.hasPrefix("#") { rest = "" }
        return (key, rest)
    }

    private static func scalarValue(_ raw: Substring, line: Int, lines: [Line], cursor: inout Int, parentIndent: Int) throws -> Value {
        let text = raw
        if text.hasPrefix("|") || text.hasPrefix(">") {
            // Blok skaler: daha girintili satırları topla.
            var collected: [Substring] = []
            var blockIndent: Int?
            while cursor < lines.count {
                let l = lines[cursor]
                if l.content.isEmpty { collected.append(""); cursor += 1; continue }
                guard l.indent > parentIndent else { break }
                blockIndent = blockIndent ?? l.indent
                let extra = String(repeating: " ", count: max(l.indent - (blockIndent ?? l.indent), 0))
                collected.append(Substring(extra + l.content))
                cursor += 1
            }
            while collected.last?.isEmpty == true { collected.removeLast() }
            let joiner = text.hasPrefix(">") ? " " : "\n"
            return .scalar(collected.joined(separator: joiner))
        }
        if text.first == "'" || text.first == "\"" {
            guard let (value, after) = try? quoted(text) else { throw Error.unterminatedQuote(line: line) }
            let tail = after.drop { $0 == " " }
            guard tail.isEmpty || tail.hasPrefix("#") else { throw Error.unexpected(line: line, "tırnaktan sonra içerik") }
            return .scalar(value)
        }
        let trimmed = stripComment(text).trimmingCharacters(in: .whitespaces)
        switch trimmed {
        case "[]": return .sequence([])
        case "{}": return .mapping([:])
        case "~", "null": return .null
        default: break
        }
        if trimmed.hasPrefix("{"), trimmed.hasSuffix("}") {
            var map: [String: Value] = [:]
            for pair in trimmed.dropFirst().dropLast().split(separator: ",") {
                guard let (k, v) = splitKey(pair.drop { $0 == " " }) else { throw Error.unexpected(line: line, "akış eşlemesi") }
                map[k] = .scalar(String(v).trimmingCharacters(in: .whitespaces))
            }
            return .mapping(map)
        }
        if trimmed.hasPrefix("[") { throw Error.unexpected(line: line, "akış dizisi desteklenmiyor") }
        return .scalar(trimmed)
    }

    private static func stripComment(_ s: Substring) -> Substring {
        if let r = s.range(of: " #") { return s[..<r.lowerBound] }
        return s
    }

    /// Tırnaklı skaler: tek tırnakta `''` → `'`; çift tırnakta `\"`, `\\`, `\n`, `\t`, `\uXXXX`.
    private static func quoted(_ s: Substring) throws -> (String, Substring) {
        guard let quote = s.first else { throw Error.unterminatedQuote(line: 0) }
        var result = ""
        var i = s.index(after: s.startIndex)
        while i < s.endIndex {
            let c = s[i]
            if c == quote {
                let next = s.index(after: i)
                if quote == "'", next < s.endIndex, s[next] == "'" {
                    result.append("'")
                    i = s.index(after: next)
                    continue
                }
                return (result, s[next...])
            }
            if quote == "\"", c == "\\" {
                let next = s.index(after: i)
                guard next < s.endIndex else { break }
                switch s[next] {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "u":
                    let hexStart = s.index(after: next)
                    guard let hexEnd = s.index(hexStart, offsetBy: 4, limitedBy: s.endIndex),
                          let code = UInt32(s[hexStart..<hexEnd], radix: 16), let scalar = Unicode.Scalar(code) else {
                        throw Error.unterminatedQuote(line: 0)
                    }
                    result.unicodeScalars.append(scalar)
                    i = hexEnd
                    continue
                default: result.append(s[next])
                }
                i = s.index(after: next)
                continue
            }
            result.append(c)
            i = s.index(after: i)
        }
        throw Error.unterminatedQuote(line: 0)
    }
}
