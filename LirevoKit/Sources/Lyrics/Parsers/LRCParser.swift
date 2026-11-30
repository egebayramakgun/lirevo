// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// LRC ve Enhanced LRC (docs/trd.md §4.2).
///
/// - Satır: bir ya da daha çok `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]` (ayraç `.` veya `:`) etiketi + metin.
///   Birden çok etiket aynı metni her zamanda yineler.
/// - Üst veri: `[ti:…]`, `[ar:…]`, `[al:…]`, `[length:…]`, `[offset:±ms]`. `offset` > 0 sözleri **erkene** alır
///   (zaman = etiket − offset), sonuç 0'ın altına inmez.
/// - Enhanced: metin içinde `<mm:ss.xx>` kelime etiketleri. Etiketten sonraki metin parçası o zamanda başlar; parça
///   birden çok kelimeyse süresi kelimelere harf sayısıyla bölünür. Sondaki boş etiket son kelimenin bitişidir.
/// - Zaman etiketsiz metin satırları yok sayılır; hiç zamanlı satır yoksa `noTimedLines`.
public enum LRCParser {
    public static func parse(_ text: String) throws -> ParsedLyrics {
        guard !text.allSatisfy(\.isWhitespace) else { throw LyricsParseError.empty }
        var metadata: [String: String] = [:]
        var raw: [(time: TimeInterval, order: Int, body: String)] = []
        var order = 0
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var rest = Substring(rawLine).drop { $0.isWhitespace }
            var times: [TimeInterval] = []
            var sawTag = false
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                sawTag = true
                if let time = parseTime(tag) {
                    times.append(time)
                } else if let colon = tag.firstIndex(of: ":"),
                          tag[..<colon].allSatisfy({ $0.isLetter }), !tag[..<colon].isEmpty {
                    let key = tag[..<colon].lowercased()
                    metadata[key] = String(tag[tag.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                } else {
                    break                       // tanınmayan etiket: satırın geri kalanı metin değil, satırı atla
                }
                rest = rest[rest.index(after: close)...]
            }
            guard sawTag, !times.isEmpty else { continue }
            for time in times {
                raw.append((time, order, String(rest)))
                order += 1
            }
        }
        guard !raw.isEmpty else { throw LyricsParseError.noTimedLines }

        let offset = (metadata["offset"].flatMap { Double($0.replacingOccurrences(of: "+", with: "")) } ?? 0) / 1000
        raw.sort { ($0.time, $0.order) < ($1.time, $1.order) }
        var enhanced = false
        let lines = raw.map { item -> ParsedLine in
            let start = max(item.time - offset, 0)
            let (text, words) = parseWords(item.body, lineStart: start, offset: offset)
            if !words.isEmpty { enhanced = true }
            return ParsedLine(start: start, text: text, words: words)
        }
        return ParsedLyrics(format: enhanced ? .elrc : .lrc, lines: lines, metadata: metadata)
    }

    /// `mm:ss`, `mm:ss.f…` (en çok 3 basamak kesir) ya da `mm:ss:ff`. Saniye < 60 olmalı. Dakika sınırsız.
    static func parseTime(_ tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              !parts[0].isEmpty, parts[0].allSatisfy(\.isASCIIDigit), let minutes = Int(parts[0]) else { return nil }
        var secondsPart = parts[1]
        var fraction: Substring = ""
        if parts.count == 3 {
            fraction = parts[2]
        } else if let dot = secondsPart.firstIndex(of: ".") {
            fraction = secondsPart[secondsPart.index(after: dot)...]
            secondsPart = secondsPart[..<dot]
        }
        guard (1...2).contains(secondsPart.count), secondsPart.allSatisfy(\.isASCIIDigit),
              let seconds = Int(secondsPart), seconds < 60 else { return nil }
        var value = Double(minutes * 60 + seconds)
        if !fraction.isEmpty {
            guard fraction.count <= 3, fraction.allSatisfy(\.isASCIIDigit), let f = Double(fraction) else { return nil }
            value += f / pow(10, Double(fraction.count))
        } else if parts.count == 3 {
            return nil
        }
        return value
    }

    /// Enhanced LRC kelime etiketleri. Etiket yoksa kelime listesi boş, metin sadeleştirilmiş satır.
    static func parseWords(_ body: String, lineStart: TimeInterval, offset: TimeInterval) -> (String, [ParsedWord]) {
        // Parçalar: (zaman, metin). İlk etiketten önceki metin satır başlangıcında başlar.
        var segments: [(time: TimeInterval?, text: String)] = []
        var current = ""
        var currentTime: TimeInterval?
        var sawWordTag = false
        var index = body.startIndex
        while index < body.endIndex {
            if body[index] == "<", let close = body[index...].firstIndex(of: ">"),
               let time = parseTime(body[body.index(after: index)..<close]) {
                segments.append((currentTime, current))
                current = ""
                currentTime = max(time - offset, 0)
                sawWordTag = true
                index = body.index(after: close)
            } else {
                current.append(body[index])
                index = body.index(after: index)
            }
        }
        segments.append((currentTime, current))
        let lineText = segments.map(\.text).joined().collapsingWhitespace
        guard sawWordTag else { return (lineText, []) }

        var words: [ParsedWord] = []
        for (i, segment) in segments.enumerated() {
            let tokens = segment.text.split(whereSeparator: \.isWhitespace).map(String.init)
            let start = segment.time ?? lineStart
            // Parçanın bitişi: bir sonraki etiketin zamanı (sondaki boş etiket dahil).
            let next = segments[(i + 1)...].first { $0.time != nil }?.time
            guard !tokens.isEmpty else { continue }
            if tokens.count == 1 {
                words.append(ParsedWord(text: tokens[0], start: start, end: next))
                continue
            }
            // Bir etikette birden çok kelime: süreyi harf sayısıyla böl (bitiş yoksa kelimeler aynı anda başlar).
            let total = Double(tokens.reduce(0) { $0 + $1.count })
            var t = start
            for token in tokens {
                if let next, next > start {
                    let end = t + (next - start) * Double(token.count) / total
                    words.append(ParsedWord(text: token, start: t, end: end))
                    t = end
                } else {
                    words.append(ParsedWord(text: token, start: start, end: nil))
                }
            }
        }
        // Bitişi bilinmeyen kelime, sonrakinin başlangıcında biter.
        for i in words.indices.dropLast() where words[i].end == nil {
            words[i].end = words[i + 1].start
        }
        return (lineText, words)
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
