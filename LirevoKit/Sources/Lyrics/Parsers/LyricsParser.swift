// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Biçim algılama ve ayrıştırıcı seçimi (docs/trd.md §4.2).
public enum LyricsParser {
    /// Biçimi içerikten tahmin eder: XML/`<tt` → TTML; `lines:` ve `start_ms` → lyricsfile; `[mm:ss` etiketi → LRC
    /// (kelime etiketi varsa sonuç `elrc`); hiçbiri → düz metin.
    public static func detect(_ text: String) -> LyricsFormat {
        let head = text.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
        if head.hasPrefix("<?xml") || head.hasPrefix("<tt") { return .ttml }
        if text.contains("start_ms:"), text.range(of: "^lines:", options: .regularExpression) != nil
            || text.contains("\nlines:") { return .lyricsfile }
        if text.range(of: #"\[\d{1,3}:\d{1,2}([.:]\d{1,3})?\]"#, options: .regularExpression) != nil { return .lrc }
        return .plain
    }

    /// `format` verilmezse algılanır. Bozuk girdide `LyricsParseError` fırlatır.
    public static func parse(_ text: String, format: LyricsFormat? = nil) throws -> ParsedLyrics {
        let clean = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        switch format ?? detect(clean) {
        case .lrc, .elrc: return try LRCParser.parse(clean)
        case .ttml: return try TTMLParser.parse(clean)
        case .lyricsfile: return try LyricsfileParser.parse(clean)
        case .plain: return try PlainTextParser.parse(clean)
        }
    }
}

/// Senkronsuz düz metin: her boş olmayan satır bir söz satırı (zaman 0). Ardışık boş satırlar tek bölüm arasıdır.
public enum PlainTextParser {
    public static func parse(_ text: String) throws -> ParsedLyrics {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { String($0).collapsingWhitespace }
            .filter { !$0.isEmpty }
            .map { ParsedLine(start: 0, text: $0) }
        guard !lines.isEmpty else { throw LyricsParseError.empty }
        return ParsedLyrics(format: .plain, lines: lines)
    }
}
