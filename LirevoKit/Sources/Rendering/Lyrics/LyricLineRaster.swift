// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import CoreText
import Lyrics

/// Bir söz satırının alfa (kaplama) bitmap'i ve kelime konumları (M5-T10 Fisheye, Metal yolu).
///
/// Kelimeler Visual stildeki gibi dengeli sıralara bölünür (`BalancedFlowLayout.rows`), her sıra ortalanır. Bitmap
/// satır başına bir kez üretilir; renk ve dolgu shader'da uygulanır, böylece karelerde yazı işi yapılmaz.
/// Koordinatlar bitmap pikselinde, sol üst köşe başlangıç.
struct LyricLineRaster: Sendable {
    struct Word: Sendable, Equatable {
        var row: Int
        var x0: Float
        var x1: Float
    }

    let width: Int
    let height: Int
    /// Bir sıranın yüksekliği (piksel).
    let rowHeight: Float
    let rows: Int
    /// İlk sıranın üst kenarı (piksel, kenar boşluğu).
    let rowTop: Float
    let words: [Word]
    /// Simge yuvaları (M5-T12 Fisheye Visual): son kelimelerden sonra, satırla birlikte ortalanmış kare alanlar.
    /// Dokuya çizilmez; simgeler ayrı geçişte bu konumlara çizilir.
    let icons: [Word]
    /// 8 bit kaplama, satır satır (ilk satır üstte).
    let pixels: [UInt8]

    /// - `fontSize`: punto (pt); `scale`: pt başına piksel (ekran ölçeği × örnekleme payı).
    /// - `maxWidth`: satırın en geniş hâli (pt).
    /// - `iconSlots`: satır sonunda simge yuvası sayısı (dengeli bölmeye kelime gibi katılır).
    /// - `inlineIcons`: simgesi kelimenin hemen sağında olan kelimeler (Visual stil, M8-T1): kelime ve simgesi dengeli
    ///   bölmede tek parça; `icons` bu kelimelerin sırasıyla simge yuvaları (kenar 0,72 × punto, aralık 0,18 × punto).
    static func make(_ line: LyricLine, fontSize: CGFloat, maxWidth: CGFloat, scale: CGFloat, iconSlots: Int = 0,
                     inlineIcons: [Int] = [], appearance: LyricsAppearance = LyricsAppearance()) -> LyricLineRaster {
        let font = appearance.nsFont(fontSize * scale)
        let texts = Self.wordTexts(line)
        let ctLines = texts.map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [
            .font: font,
            // Renk bağlamdan (beyaz kaplama); yoksa CoreText siyah çizer.
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])) }
        let iconSize = iconSide(fontSize: fontSize, scale: scale)
        let textWidths = ctLines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
        let inline = Set(inlineIcons.filter { $0 < ctLines.count })
        let inlineGap = fontSize * 0.18 * scale, inlineSide = fontSize * 0.72 * scale
        let widths = textWidths.enumerated().map { inline.contains($0.offset) ? $0.element + inlineGap + inlineSide : $0.element }
            + Array(repeating: iconSize, count: iconSlots)
        let spacing = fontSize * 0.28 * scale
        let rows = BalancedFlowLayout.rows(widths, maxWidth: maxWidth * scale, spacing: spacing)
        let rowHeight = (fontSize * 1.15 * scale).rounded(.up)
        let pad = (fontSize * 0.12 * scale).rounded(.up)
        let rowWidths = rows.map { row in row.map { widths[$0] }.reduce(0, +) + spacing * CGFloat(max(row.count - 1, 0)) }
        let width = Int(((rowWidths.max() ?? 0) + pad * 2).rounded(.up)).clamped(1, 16384)
        let height = Int((rowHeight * CGFloat(max(rows.count, 1)) + pad * 2).rounded(.up)).clamped(1, 16384)

        var pixels = [UInt8](repeating: 0, count: width * height)
        var words = [Word](repeating: Word(row: 0, x0: 0, x1: 0), count: widths.count)
        var inlineSlots: [Int: Word] = [:]
        let ascent = font.ascender, descent = -font.descender
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.setAllowsFontSmoothing(false)
            context.setShouldAntialias(true)
            for (rowIndex, row) in rows.enumerated() {
                var x = (CGFloat(width) - rowWidths[rowIndex]) / 2
                // Sıranın taban çizgisi: sıra kutusunda dikey ortalanmış ascent+descent (CG'de y yukarı).
                let rowTop = pad + rowHeight * CGFloat(rowIndex)
                let baselineFromTop = rowTop + (rowHeight - (ascent + descent)) / 2 + ascent
                for index in row {
                    if index < ctLines.count {
                        context.textPosition = CGPoint(x: x, y: CGFloat(height) - baselineFromTop)
                        CTLineDraw(ctLines[index], context)
                    }
                    if index < ctLines.count {
                        words[index] = Word(row: rowIndex, x0: Float(x), x1: Float(x + textWidths[index]))
                        if inline.contains(index) {
                            let slotX = x + textWidths[index] + inlineGap
                            inlineSlots[index] = Word(row: rowIndex, x0: Float(slotX), x1: Float(slotX + inlineSide))
                        }
                    } else {
                        words[index] = Word(row: rowIndex, x0: Float(x), x1: Float(x + widths[index]))
                    }
                    x += widths[index] + spacing
                }
            }
        }
        return LyricLineRaster(width: width, height: height, rowHeight: Float(rowHeight), rows: max(rows.count, 1),
                               rowTop: Float(pad), words: Array(words.prefix(ctLines.count)),
                               icons: inline.isEmpty ? Array(words.dropFirst(ctLines.count))
                                   : inline.sorted().compactMap { inlineSlots[$0] },
                               pixels: pixels)
    }

    /// Kelime stilleri (M7S, Odak) için: her kelime kendi sırasında, çevresinde `pad` kadar boşlukla. Mip bulanıklığı ve
    /// parıltı komşu kelimeye ya da sıraya taşmaz; kelime kutusu boşluğuyla birlikte örneklenir, kenarda kesik iz kalmaz.
    /// `words[i]`: i. sıra, x0…x1 yazının kendisi; sıra yüksekliği yazı + 2 × `pad`.
    static func makeIsolated(_ line: LyricLine, fontSize: CGFloat, scale: CGFloat,
                             appearance: LyricsAppearance = LyricsAppearance()) -> (raster: LyricLineRaster, pad: Float) {
        let font = appearance.nsFont(fontSize * scale)
        let ctLines = wordTexts(line).map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])) }
        let widths = ctLines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
        let textHeight = (fontSize * 1.15 * scale).rounded(.up)
        // Mip 4 (parıltı) bir dokuyu 16 piksellik bloklara ortalar: boşluk bunun iki katından az olmasın.
        let pad = max((fontSize * 0.5 * scale).rounded(.up), 32)
        let rowHeight = textHeight + pad * 2
        let width = Int(((widths.max() ?? 0) + pad * 2).rounded(.up)).clamped(1, 16384)
        let height = Int((rowHeight * CGFloat(max(ctLines.count, 1))).rounded(.up)).clamped(1, 16384)
        var pixels = [UInt8](repeating: 0, count: width * height)
        var words: [Word] = []
        let ascent = font.ascender, descent = -font.descender
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.setAllowsFontSmoothing(false)
            context.setShouldAntialias(true)
            for (index, ctLine) in ctLines.enumerated() {
                let x = (CGFloat(width) - widths[index]) / 2
                let baselineFromTop = rowHeight * CGFloat(index) + pad + (textHeight - (ascent + descent)) / 2 + ascent
                context.textPosition = CGPoint(x: x, y: CGFloat(height) - baselineFromTop)
                CTLineDraw(ctLine, context)
                words.append(Word(row: index, x0: Float(x), x1: Float(x + widths[index])))
            }
        }
        return (LyricLineRaster(width: width, height: height, rowHeight: Float(rowHeight), rows: max(ctLines.count, 1),
                                rowTop: 0, words: words, icons: [], pixels: pixels), Float(pad))
    }

    /// Simge karesinin kenarı (piksel): yazı boyunun 0,9'u.
    static func iconSide(fontSize: CGFloat, scale: CGFloat) -> CGFloat {
        (fontSize * 0.9 * scale).rounded()
    }

    /// Kelime metinleri: zamanlı kelimeler, yoksa boşluklarla bölünmüş metin.
    static func wordTexts(_ line: LyricLine) -> [String] {
        if !line.words.isEmpty { return line.words.map(\.text) }
        return line.text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Varsayılan: SF Pro Rounded, yarı kalın (Visual ile aynı yazı).
    static func font(size: CGFloat) -> NSFont { LyricsAppearance().nsFont(size) }
}

private extension Int {
    func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(Swift.max(self, low), high) }
}
