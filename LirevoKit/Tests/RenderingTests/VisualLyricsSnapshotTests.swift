// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import Lyrics
import SwiftUI
import Testing
@testable import Rendering

/// M5-T9 kabul ölçütü: Visual stilin snapshot testleri. Referanslar `Snapshots/` altında (PNG).
///
/// - Kayıt: `LIREVO_RECORD_SNAPSHOTS=1 swift test --filter VisualLyricsSnapshotTests` referansları yeniden yazar.
/// - Karşılaştırma: kanal farkı 24/255'i aşan piksel oranı ≤ %0,1. Yazı tipi çizimi makineye göre değişebildiği için
///   CI'da (`CI` ortam değişkeni) yalnız görüntünün boş olmadığı denetlenir.
extension GPUSuites {
@MainActor
@Suite(.serialized) struct VisualLyricsSnapshotTests {
    static let size = CGSize(width: 900, height: 280)
    static let colors = LyricsColors(lyric: SIMD3(0.96, 0.96, 0.97), highlight: SIMD3(1, 0.42, 0.6), secondary: SIMD3(0.55, 0.55, 0.6))

    static func line(_ index: Int, _ start: Double, _ words: [(String, Double, Double)], quality: TimingQuality) -> LyricLine {
        LyricLine(index: index, start: start, end: words.last!.2 + 0.4, text: words.map(\.0).joined(separator: " "),
                  words: words.map { LyricWord(text: $0.0, start: $0.1, end: $0.2, quality: quality) })
    }

    static let lines: [LyricLine] = [
        line(0, 1, [("Kağıttan", 1, 1.8), ("gemiler", 1.8, 2.6), ("yola", 2.6, 3.0), ("çıkar", 3.0, 3.8)], quality: .exact),
        line(1, 5, [("Paper", 5, 5.6), ("ships", 5.6, 6.2), ("are", 6.2, 6.4), ("sailing", 6.4, 7.2), ("out", 7.2, 7.6)], quality: .estimated),
        line(2, 9, [("Following", 9, 9.6), ("the", 9.6, 9.8), ("harbor", 9.8, 10.4), ("lights", 10.4, 11)], quality: .estimated),
        line(3, 12, [("Every", 12, 12.3), ("lantern", 12.3, 12.8), ("on", 12.8, 12.9), ("the", 12.9, 13), ("hill", 13, 13.4),
                     ("counts", 13.4, 13.8), ("the", 13.8, 13.9), ("steps", 13.9, 14.3), ("we", 14.3, 14.4), ("never", 14.4, 14.8),
                     ("took", 14.8, 15.2), ("together", 15.2, 16)], quality: .estimated),
    ]

    static var timeline: LyricsTimeline {
        LyricsTimeline(document: LyricsDocument(trackID: "t", provider: .local, language: "tr", isInstrumental: false, lines: lines, quality: .estimated))
    }

    func render(_ view: some View) throws -> CGImage {
        let renderer = ImageRenderer(content: view
            .frame(width: Self.size.width, height: Self.size.height)
            .background(Color(.sRGB, red: 0.35, green: 0.42, blue: 0.5)))
        renderer.scale = 1
        renderer.isOpaque = true
        return try #require(renderer.cgImage)
    }

    func visual(at time: TimeInterval, instrumental: Bool = false) throws -> CGImage {
        let tl = Self.timeline
        return try render(VisualLyricsView(lines: tl.lines, frame: tl.frame(at: time), isInstrumental: instrumental,
                                           colors: Self.colors, appearance: LyricsAppearance(fontSize: 44, maxWidth: 760)))
    }

    @Test func exactWordMidFill() throws { try assertSnapshot(try visual(at: 2.2), "visual-exact-mid") }
    @Test func estimatedSoftFill() throws { try assertSnapshot(try visual(at: 6.6), "visual-estimated-soft") }
    @Test func gapShowsUpcomingLine() throws { try assertSnapshot(try visual(at: 8.7), "visual-gap-upcoming") }
    @Test func longLineWrapsBalanced() throws { try assertSnapshot(try visual(at: 14.5), "visual-long-balanced") }
    /// M5-T15: uzun enstrümantal arada (3–20 sn) Visual satır yerine noktaları çizer.
    @Test func instrumentalBreakShowsDots() throws {
        let line = { (i: Int, start: Double, end: Double) in
            LyricLine(index: i, start: start, end: end, text: "line \(i)", words: [LyricWord(text: "line", start: start, end: end, quality: .estimated)])
        }
        let tl = LyricsTimeline(document: LyricsDocument(trackID: "b", provider: .local, language: "en", isInstrumental: false,
                                                         lines: [line(0, 1, 3), line(1, 20, 22)], quality: .estimated))
        #expect(tl.frame(at: 10).isInstrumentalBreak)
        let breakImage = try render(VisualLyricsView(lines: tl.lines, frame: tl.frame(at: 10), colors: Self.colors,
                                                     appearance: LyricsAppearance(fontSize: 44, maxWidth: 760)))
        let dots = try render(VisualLyricsView(lines: tl.lines, frame: tl.frame(at: 10), isInstrumental: true, colors: Self.colors,
                                               appearance: LyricsAppearance(fontSize: 44, maxWidth: 760)))
        // Ara görüntüsü enstrümantal noktalarla aynı (satır metni yok).
        let a = try rgba(breakImage), b = try rgba(dots)
        #expect(zip(a, b).filter { abs(Int($0) - Int($1)) > 24 }.count == 0)
    }

    @Test func instrumentalDots() throws { try assertSnapshot(try visual(at: 0.5, instrumental: true), "visual-instrumental") }

    /// Simgeler: satır 0'da "gemiler" (SF Symbol) ve "çıkar" (emoji); satır 1'de "ships" (emoji).
    static let icons = LyricsIconSet(trackID: "t", lines: [
        [LineIcon(wordIndex: 1, symbol: "sailboat.fill", emoji: "⛵"), LineIcon(wordIndex: 3, symbol: nil, emoji: "🌊")],
        [LineIcon(wordIndex: 1, symbol: nil, emoji: "⛵")],
    ])

    func visualIcons(at time: TimeInterval) throws -> CGImage {
        let tl = Self.timeline
        return try render(VisualLyricsView(lines: tl.lines, frame: tl.frame(at: time), icons: Self.icons, colors: Self.colors,
                                           appearance: LyricsAppearance(fontSize: 44, maxWidth: 760)))
    }

    /// "gemiler" söyleniyor: simgesi vurgu renginde pop'ta; "çıkar"ın emojisi henüz soluk.
    @Test func iconPopsNextToActiveWord() throws { try assertSnapshot(try visualIcons(at: 2.4), "visual-icon-active") }
    /// Boşlukta sıradaki satır: simgesi soluk bekliyor (satır ortasında boşluk yok).
    @Test func iconPendingOnUpcomingLine() throws { try assertSnapshot(try visualIcons(at: 4.5), "visual-icon-pending") }
    /// Simge durumları: kelimeden önce soluk ikincil, söylenince vurgu renginde pop, satır bitince söz renginde %40.
    @Test func iconStates() {
        let tl = Self.timeline, line = tl.lines[0], icon = Self.icons.lines[0][0]
        func look(_ t: TimeInterval, active: Bool) -> (SIMD3<Double>, Double, Double) {
            let l = WordIconView(icon: icon, pop: IconPop.state(icon, line: line, lineIndex: 0, frame: tl.frame(at: t)),
                                 isActiveLine: active, colors: Self.colors, size: 44).look
            return (l.color, l.scale, l.opacity)
        }
        #expect(look(1.2, active: true) == (Self.colors.secondary, 0.85, 0.35))
        let popping = look(2.0, active: true)
        #expect(popping.0 == Self.colors.highlight && popping.2 == 1 && popping.1 > 1)
        #expect(look(4.5, active: false) == (Self.colors.lyric, 1, 0.4))
    }

    @Test func balancedRowsAvoidOrphans() {
        // 5 eşit kelime, sığan genişlik 4 kelime: açgözlü 4+1, dengeli 3+2.
        let rows = BalancedFlowLayout.rows([100, 100, 100, 100, 100], maxWidth: 440, spacing: 10)
        #expect(rows.map(\.count) == [3, 2])
        #expect(BalancedFlowLayout.rows([100, 100], maxWidth: 1000, spacing: 10) == [[0, 1]])
        #expect(BalancedFlowLayout.rows([], maxWidth: 100, spacing: 10).isEmpty)
        #expect(BalancedFlowLayout.rows([500], maxWidth: 100, spacing: 10) == [[0]])
    }

    /// M5-T9 elle test bulgusu: düzen ölçümde dengeli genişliği (satırların en genişi) bildirir, yerleşimde o genişlik
    /// (piksele yuvarlanmış, toplama sırası farklı) geri gelir. Bölme aynı kalmalı; yoksa fazladan bir sıra çıkar ve
    /// ayrılan yüksekliğin dışına, sonraki satırın üstüne taşar.
    @Test func balancedRowsStableAtReportedWidth() {
        let widths: [CGFloat] = [151.37, 88.21, 63.9, 120.44, 97.03, 71.6, 133.12, 58.47]
        let spacing: CGFloat = 12.32
        for maxWidth: CGFloat in [400, 520, 640, 800] {
            let rows = BalancedFlowLayout.rows(widths, maxWidth: maxWidth, spacing: spacing)
            let reported = rows.map { row in row.map { widths[$0] }.reduce(0, +) + spacing * CGFloat(row.count - 1) }.max()!
            for placed in [reported, (reported * 2).rounded(.down) / 2, reported - 0.5] {
                #expect(BalancedFlowLayout.rows(widths, maxWidth: placed, spacing: spacing) == rows,
                        "maxWidth \(maxWidth), reported \(reported), placed \(placed)")
            }
        }
    }

    @Test func wordStates() {
        let tl = Self.timeline
        let line = FocusLine(line: tl.lines[0], frame: tl.frame(at: 2.2), isActive: true, colors: Self.colors, appearance: LyricsAppearance())
        #expect(line.state(0) == .past && line.state(2) == .future)
        guard case let .active(p) = line.state(1) else { Issue.record("aktif değil"); return }
        #expect(abs(p - 0.5) < 1e-9)
        let gap = FocusLine(line: tl.lines[0], frame: tl.frame(at: 4.5), isActive: false, colors: Self.colors, appearance: LyricsAppearance())
        #expect(gap.state(3) == .past)
    }

    // MARK: Karşılaştırma

    func assertSnapshot(_ image: CGImage, _ name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Snapshots/\(name).png")
        let env = ProcessInfo.processInfo.environment
        let pixels = try rgba(image)
        #expect(Set(pixels.enumerated().filter { $0.offset % 4 != 3 }.map(\.element)).count > 8, "görüntü boş", sourceLocation: sourceLocation)
        if env["LIREVO_RECORD_SNAPSHOTS"] == "1" {
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])!.write(to: url)
            return
        }
        if env["CI"] != nil { return }
        let data = try Data(contentsOf: url)
        let reference = try #require(NSBitmapImageRep(data: data)?.cgImage, sourceLocation: sourceLocation)
        #expect(reference.width == image.width && reference.height == image.height, sourceLocation: sourceLocation)
        let expected = try rgba(reference)
        var differing = 0
        for i in stride(from: 0, to: min(pixels.count, expected.count), by: 4) {
            let d = (0..<3).map { abs(Int(pixels[i + $0]) - Int(expected[i + $0])) }.max()!
            if d > 24 { differing += 1 }
        }
        let ratio = Double(differing) / Double(pixels.count / 4)
        if ratio > 0.001 {
            let failed = url.deletingPathExtension().appendingPathExtension("failed.png")
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: failed)
        }
        #expect(ratio <= 0.001, "\(name): %\(String(format: "%.2f", ratio * 100)) piksel farklı", sourceLocation: sourceLocation)
    }

    func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }
}
}
