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
    static func make(_ line: LyricLine, fontSize: CGFloat, maxWidth: CGFloat, scale: CGFloat, iconSlots: Int = 0) -> LyricLineRaster {
        let font = Self.font(size: fontSize * scale)
        let texts = Self.wordTexts(line)
        let ctLines = texts.map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [
            .font: font,
            // Renk bağlamdan (beyaz kaplama); yoksa CoreText siyah çizer.
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])) }
        let iconSize = iconSide(fontSize: fontSize, scale: scale)
        let widths = ctLines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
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
                    words[index] = Word(row: rowIndex, x0: Float(x), x1: Float(x + widths[index]))
                    x += widths[index] + spacing
                }
            }
        }
        return LyricLineRaster(width: width, height: height, rowHeight: Float(rowHeight), rows: max(rows.count, 1),
                               rowTop: Float(pad), words: Array(words.prefix(ctLines.count)),
                               icons: Array(words.dropFirst(ctLines.count)), pixels: pixels)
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

    /// SF Pro Rounded, yarı kalın (Visual ile aynı yazı).
    static func font(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .semibold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: size) ?? base
    }
}

private extension Int {
    func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(Swift.max(self, low), high) }
}
