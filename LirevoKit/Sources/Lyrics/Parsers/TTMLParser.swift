// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// TTML (docs/trd.md §4.2): satır `<p begin end>`, kelime/hece `<span begin end>`.
///
/// - Zamanlar: saat biçimi `hh:mm:ss(.fff)`, `mm:ss(.fff)`, `ss(.fff)`, kare `hh:mm:ss:ff` (`ttp:frameRate`, varsayılan
///   30) ya da ofset `12.3s`, `450ms`, `1.5m`, `0.1h`.
/// - Zamanlar **mutlak** kabul edilir: üst öğenin `begin`'i eklenmez. TTML standardı göreli ister, ama söz
///   dosyalarında (Apple biçimi) `div` ve `p` zamanları aynı mutlak eksendedir.
/// - Aralarında boşluk olmayan bitişik span'lar (heceler) tek kelimede birleşir.
/// - `ttm:role` değeri `x-` ile başlayan span'lar (arka vokal, çeviri, okunuş) ve içerikleri alınmaz.
/// - `p` zamanı yoksa ilk ve son kelimeden çıkarılır; zamansız satır atlanır. Zamanlı satır yoksa `noTimedLines`,
///   XML bozuksa `malformed`.
public enum TTMLParser {
    public static func parse(_ text: String) throws -> ParsedLyrics {
        guard !text.allSatisfy(\.isWhitespace) else { throw LyricsParseError.empty }
        let collector = Collector()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = collector
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            throw LyricsParseError.malformed(parser.parserError.map { String(describing: $0) } ?? "xml")
        }
        guard collector.sawRoot else { throw LyricsParseError.malformed("tt öğesi yok") }
        let lines = collector.lines.sorted { $0.start < $1.start }
        guard !lines.isEmpty else { throw LyricsParseError.noTimedLines }
        var metadata: [String: String] = [:]
        if let language = collector.language { metadata["language"] = language }
        return ParsedLyrics(format: .ttml, lines: lines, metadata: metadata)
    }

    /// TTML zaman ifadesi → saniye.
    static func parseTime(_ value: String, frameRate: Double = 30) -> TimeInterval? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty else { return nil }
        let units: [(String, Double)] = [("ms", 0.001), ("h", 3600), ("m", 60), ("s", 1), ("f", 1 / frameRate)]
        for (suffix, scale) in units where v.hasSuffix(suffix) {
            let number = v.dropLast(suffix.count)
            guard number.allSatisfy({ $0.isASCIIDigit || $0 == "." }), let n = Double(number) else { return nil }
            return n * scale
        }
        let parts = v.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCIIDigit || $0 == "." } }) else { return nil }
        var frames = 0.0
        var clock = parts.map(String.init)
        if clock.count == 4 {
            guard let f = Double(clock.removeLast()) else { return nil }
            frames = f / frameRate
        }
        var seconds = 0.0
        for (i, part) in clock.enumerated() {
            guard let n = Double(part) else { return nil }
            // Son bileşen dışındakiler tam sayı olmalı; dakika/saniye < 60 (ilk bileşen hariç).
            if i < clock.count - 1, part.contains(".") { return nil }
            if i > 0, n >= 60 { return nil }
            seconds = seconds * 60 + n
        }
        return seconds + frames
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var lines: [ParsedLine] = []
        var language: String?
        var sawRoot = false
        private var frameRate = 30.0

        // Açık `p`.
        private var inParagraph = false
        private var paragraphBegin: TimeInterval?
        private var paragraphEnd: TimeInterval?
        private var paragraphText = ""
        private var tokens: [(text: String, start: TimeInterval, end: TimeInterval?, joinsPrevious: Bool)] = []
        // Açık span yığını: zamanlı mı, atlanıyor mu.
        private var spanStack: [(timed: Bool, skipped: Bool, begin: TimeInterval?, end: TimeInterval?, text: String)] = []
        private var boundaryPending = true

        private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

        private var skipping: Bool { spanStack.contains { $0.skipped } }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = local(elementName)
            switch name {
            case "tt":
                sawRoot = true
                language = attributes["xml:lang"].flatMap { $0.isEmpty ? nil : $0 }
                if let rate = attributes["ttp:frameRate"].flatMap(Double.init), rate > 0 { frameRate = rate }
            case "p":
                inParagraph = true
                paragraphBegin = attributes["begin"].flatMap { TTMLParser.parseTime($0, frameRate: frameRate) }
                paragraphEnd = attributes["end"].flatMap { TTMLParser.parseTime($0, frameRate: frameRate) }
                paragraphText = ""
                tokens = []
                spanStack = []
                boundaryPending = true
            case "span" where inParagraph:
                let role = attributes["ttm:role"] ?? attributes["role"] ?? ""
                let begin = attributes["begin"].flatMap { TTMLParser.parseTime($0, frameRate: frameRate) }
                var end = attributes["end"].flatMap { TTMLParser.parseTime($0, frameRate: frameRate) }
                if end == nil, let begin, let dur = attributes["dur"].flatMap({ TTMLParser.parseTime($0, frameRate: frameRate) }) {
                    end = begin + dur
                }
                spanStack.append((begin != nil, role.hasPrefix("x-"), begin, end, ""))
            case "br" where inParagraph && !skipping:
                paragraphText += " "
                boundaryPending = true
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inParagraph, !skipping else { return }
            paragraphText += string
            if let top = spanStack.indices.last(where: { spanStack[$0].timed }) {
                spanStack[top].text += string
            } else if string.contains(where: \.isWhitespace) {
                boundaryPending = true
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = local(elementName)
            if name == "span", inParagraph, let span = spanStack.popLast() {
                guard !span.skipped, !skipping else { return }
                if span.timed, let begin = span.begin {
                    let leading = span.text.first?.isWhitespace ?? false
                    let trailing = span.text.last?.isWhitespace ?? false
                    let word = span.text.collapsingWhitespace
                    if !word.isEmpty {
                        // Span içinde birden çok kelime olabilir: ilki zamanı alır, diğerleri aynı aralığı paylaşır.
                        let pieces = word.split(separator: " ").map(String.init)
                        for (i, piece) in pieces.enumerated() {
                            let joins = i == 0 && !(boundaryPending || leading) && !tokens.isEmpty
                            tokens.append((piece, begin, span.end, joins))
                        }
                    }
                    boundaryPending = trailing
                } else if let parent = spanStack.indices.last(where: { spanStack[$0].timed }) {
                    spanStack[parent].text += span.text
                }
            } else if name == "p", inParagraph {
                finishParagraph()
            }
        }

        private func finishParagraph() {
            inParagraph = false
            var words: [ParsedWord] = []
            for token in tokens {
                if token.joinsPrevious, var last = words.popLast() {
                    last.text += token.text
                    last.end = token.end ?? last.end
                    words.append(last)
                } else {
                    words.append(ParsedWord(text: token.text, start: token.start, end: token.end))
                }
            }
            for i in words.indices.dropLast() where words[i].end == nil { words[i].end = words[i + 1].start }
            let start = paragraphBegin ?? words.first?.start
            guard let start else { return }
            let end = paragraphEnd ?? words.last?.end
            if words.last?.end == nil, let end, !words.isEmpty { words[words.count - 1].end = end }
            lines.append(ParsedLine(start: start, end: end, text: paragraphText.collapsingWhitespace, words: words))
        }
    }
}
