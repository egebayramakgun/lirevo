// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Lyrics
import SwiftUI
import Language
import Testing
@testable import Rendering

/// M5-T10/T11: Fisheye ve Ship — kayma eğrisi, yığın yerleşimi, duvar projeksiyonu, satır rasterleştirmesi, renk durumu
/// ve Metal snapshot'ları.
@MainActor
@Suite struct FisheyeScrollTests {
    static let lines = GPUSuites.VisualLyricsSnapshotTests.lines

    @Test func springGoesFromZeroToOneWithSmallOvershoot() {
        #expect(FisheyeScroll.spring(-1) == 0)
        #expect(FisheyeScroll.spring(0) == 0)
        #expect(FisheyeScroll.spring(5) == 1)
        let samples = stride(from: 0.0, through: FisheyeScroll.settle, by: 0.01).map(FisheyeScroll.spring)
        #expect(samples.max()! < 1.01)                  // damping 0,85: aşma ~%0,6
        #expect(abs(FisheyeScroll.spring(FisheyeScroll.settle - 0.001) - 1) < 0.001)   // yerleşme anında sıçrama yok
        #expect(FisheyeScroll.spring(0.32) > 0.9)       // ui_ux_brief: geçiş ~320 ms
    }

    @Test func positionScrollsContinuouslyIntoTheNextLine() {
        let timeline = GPUSuites.VisualLyricsSnapshotTests.timeline
        func position(_ t: Double) -> Double { FisheyeScroll.position(lines: Self.lines, frame: timeline.frame(at: t), reduceMotion: false)! }
        // İlk satırdan önce: ilk satır ortada (sonraki satır olarak).
        #expect(position(0) == 0)
        // Satır 0 bitti (4,2), satır 1 5'te: boşlukta 4,4'e kadar satır 0; sonra satır 1'e kayar.
        #expect(position(4.3) == 0)
        let start = FisheyeScroll.focusStart(Self.lines, 1)
        #expect(abs(start - 4.4) < 1e-9)
        #expect(position(4.45) > 0 && position(4.45) < 0.2)
        #expect(position(5.0) > 0.9)
        #expect(position(6.0) == 1)
        // Kare kare: kayma tek yönlü ve sıçramasız (ardışık 1/60 sn arasında < 0,1 satır).
        var last = position(4.0)
        for t in stride(from: 4.0, through: 13.0, by: 1.0 / 60) {
            let p = position(t)
            #expect(abs(p - last) < 0.1, "t=\(t)")
            last = p
        }
    }

    /// Satırlar yaydan hızlı değişince (0,4 sn arayla) konum sıçramaz ve geri gitmez.
    @Test func fastLinesStayContinuous() {
        let lines = (0..<12).map { i in
            LyricLine(index: i, start: 10 + Double(i) * 0.4, end: 10 + Double(i + 1) * 0.4, text: "satır \(i)", words: [])
        }
        let timeline = LyricsTimeline(document: LyricsDocument(trackID: "t", provider: .local, language: "tr",
                                                               isInstrumental: false, lines: lines, quality: .estimated))
        var last = FisheyeScroll.position(lines: lines, frame: timeline.frame(at: 9.5), reduceMotion: false)!
        for t in stride(from: 9.5, through: 16.0, by: 1.0 / 120) {
            let p = FisheyeScroll.position(lines: lines, frame: timeline.frame(at: t), reduceMotion: false)!
            #expect(p - last > -0.01 && p - last < 0.1, "t=\(t): \(last) → \(p)")
            last = p
        }
        #expect(abs(last - 11) < 1e-9)
    }

    @Test func reduceMotionJumpsToFocus() {
        let frame = GPUSuites.VisualLyricsSnapshotTests.timeline.frame(at: 5.02)
        #expect(FisheyeScroll.position(lines: Self.lines, frame: frame, reduceMotion: true) == 1)
        #expect(FisheyeScroll.position(lines: [], frame: .empty(at: 0), reduceMotion: false) == nil)
    }

    @Test func onlyNearbyLinesAreDrawn() {
        #expect(FisheyeScroll.visibleRange(position: 10, count: 40) == 7..<14)        // 7 satır
        #expect(FisheyeScroll.visibleRange(position: 10.5, count: 40) == 7..<15)
        #expect(FisheyeScroll.visibleRange(position: 0, count: 40) == 0..<4)
        #expect(FisheyeScroll.visibleRange(position: 39, count: 40) == 36..<40)
        #expect(FisheyeScroll.scale(0) == 1)
        #expect(FisheyeScroll.scale(2) < 0.6)
        #expect(FisheyeScroll.opacity(3.5) == 0)
    }

    @Test func stackCentersFractionalPositionWithoutOverlap() {
        let heights: [CGFloat] = [50, 100, 50, 50, 50]          // satır 1 iki sıra
        let gap: CGFloat = 13
        for position in stride(from: 3.0, through: 7.0, by: 0.25) {
            let first = 3
            let centers = FisheyeStack.centers(heights: heights, first: first, position: position, gap: gap)
            // Kesirli konum ortada: tam sayıda o satır 0'da, arada iki komşunun arasında.
            if position == position.rounded() {
                #expect(abs(centers[Int(position) - first]) < 1e-9)
            }
            // Ölçekli satırlar üst üste binmez.
            for i in 1..<heights.count {
                let scaleA = CGFloat(FisheyeScroll.scale(Double(first + i - 1) - position))
                let scaleB = CGFloat(FisheyeScroll.scale(Double(first + i) - position))
                let bottomA = centers[i - 1] + heights[i - 1] * scaleA / 2
                let topB = centers[i] - heights[i] * scaleB / 2
                #expect(topB - bottomA >= gap * min(scaleA, scaleB) - 1e-9, "position \(position), satır \(i)")
            }
        }
        #expect(FisheyeStack.centers(heights: [], first: 0, position: 0, gap: 10).isEmpty)
        #expect(FisheyeStack.centers(heights: [40], first: 0, position: 0, gap: 10) == [0])
    }

    @Test func styleSetting() {
        #expect(LyricsStyle(setting: "fisheye") == .fisheye)
        #expect(LyricsStyle(setting: "visual") == .visual)
        #expect(LyricsStyle(setting: "ship") == .ship)
        #expect(LyricsStyle(setting: "fisheyeVisual") == .fisheye)               // kaldırıldı: Fisheye + simgeler
        #expect(LyricsStyle(setting: "other") == nil)
        #expect(LyricsStyle.allCases.allSatisfy { $0.isMetal })                 // M8-T1: Visual da Metal
        #expect(LyricsStyle(setting: nil) == nil)
        #expect(LyricsAppearance(fontSize: 44).contentHeight(for: .fisheye) > LyricsAppearance(fontSize: 44).contentHeight(for: .visual))
    }
}

@MainActor
@Suite struct LyricLineRasterTests {
    static func line(_ text: String) -> LyricLine {
        let parts = text.split(separator: " ").map(String.init)
        return LyricLine(index: 0, start: 0, end: Double(parts.count), text: text,
                         words: parts.enumerated().map { LyricWord(text: $1, start: Double($0), end: Double($0 + 1), quality: .exact) })
    }

    @Test func wordsAreLaidOutLeftToRightInBalancedRows() {
        let short = LyricLineRaster.make(Self.line("Kağıttan gemiler"), fontSize: 40, maxWidth: 800, scale: 2)
        #expect(short.rows == 1 && short.words.count == 2)
        #expect(short.words[0].x1 < short.words[1].x0)                         // boşluk
        #expect(short.pixels.contains { $0 > 200 })                            // gerçekten çizildi
        #expect(abs((short.words[0].x0 + short.words[1].x1) / 2 - Float(short.width) / 2) < 2)   // ortalı

        let long = LyricLineRaster.make(Self.line("Every lantern on the hill counts the steps we never took together"),
                                        fontSize: 40, maxWidth: 500, scale: 1)
        #expect(long.rows >= 2)
        #expect(long.words.map(\.row) == long.words.map(\.row).sorted())      // sıralar sırayla
        let lastRow = long.words.filter { $0.row == long.rows - 1 }.count
        #expect(lastRow > 1)                                                   // dengeli: son sırada tek kelime yok
        #expect(Float(long.height) >= long.rowTop + long.rowHeight * Float(long.rows))
    }

    @Test func untimedLinesSplitOnWhitespace() {
        let line = LyricLine(index: 0, start: 0, end: 1, text: "yalnız  satır zamanlı", words: [])
        #expect(LyricLineRaster.wordTexts(line) == ["yalnız", "satır", "zamanlı"])
    }

    /// Aktif satırda dolgu kenarı kelimeyle ilerler; `estimated` yumuşak, `exact` keskin (FocusLine ile aynı kural).
    @Test func activeWordFillMovesAcrossTheWord() {
        let tl = GPUSuites.VisualLyricsSnapshotTests.timeline
        let lines = tl.lines
        let raster = LyricLineRaster.make(lines[1], fontSize: 40, maxWidth: 800, scale: 1)
        func uniforms(_ t: Double) -> LyricsLineUniforms {
            var u = LyricsLineUniforms(center: .zero, size: .zero, textureSize: .zero, expand: 0, opacity: 1, state: 0, rowTop: 0,
                                    rowHeight: 1, lyric: .zero, highlight: .zero, secondary: .zero)
            LyricsMetalRenderer.applyState(&u, line: lines[1], index: 1, raster: raster, frame: tl.frame(at: t))
            return u
        }
        let early = uniforms(6.45), late = uniforms(7.1)          // "sailing" 6,4–7,2
        #expect(early.state == 2 && late.state == 2)
        #expect(early.wordStart == raster.words[3].x0 && early.wordEnd == raster.words[3].x1)
        #expect(early.fillX < late.fillX)
        #expect(early.feather > 1)                                 // estimated → yumuşak
        #expect(uniforms(4.0).state == 1)                          // başlamamış satır: gelecek
        #expect(uniforms(8.5).state == 0)                          // bitmiş satır: geçmiş

        let exactRaster = LyricLineRaster.make(lines[0], fontSize: 40, maxWidth: 800, scale: 1)
        var u = LyricsLineUniforms(center: .zero, size: .zero, textureSize: .zero, expand: 0, opacity: 1, state: 0, rowTop: 0,
                                    rowHeight: 1, lyric: .zero, highlight: .zero, secondary: .zero)
        LyricsMetalRenderer.applyState(&u, line: lines[0], index: 0, raster: exactRaster, frame: tl.frame(at: 2.2))
        #expect(u.state == 2 && u.feather == 1)                    // exact → keskin
    }

    /// M7-T3: yazı tipi ailesi, ağırlık ve boyut seçimi; Metal dokusu seçilen yazıyla çizilir.
    @Test func fontChoices() {
        #expect(LyricsAppearance.fontSize(forSize: "S") == 32 && LyricsAppearance.fontSize(forSize: "L") == 44
            && LyricsAppearance.fontSize(forSize: "XL") == 54 && LyricsAppearance.fontSize(forSize: "?") == 44)
        let mono = LyricsAppearance(fontFamily: .sfMono, fontWeight: .regular).nsFont(40)
        #expect(mono.fontDescriptor.symbolicTraits.contains(.monoSpace))
        let rounded = LyricsAppearance().nsFont(40)
        let line = Self.line("illi mmmm")
        let a = LyricLineRaster.make(line, fontSize: 40, maxWidth: 2000, scale: 1)
        let b = LyricLineRaster.make(line, fontSize: 40, maxWidth: 2000, scale: 1, appearance: LyricsAppearance(fontFamily: .sfMono))
        #expect(a.width != b.width && rounded != mono)
    }

    /// M5-T15 yavaş kayan mod: kelime zamanı olmayan aktif satır bütün olarak söz renginde, sonrakiler gelecek.
    @Test func wordlessActiveLineIsLitAsAWhole() {
        let lines = [LyricLine(index: 0, start: 1, end: 5, text: "plain words only", words: []),
                     LyricLine(index: 1, start: 5, end: 9, text: "next plain line", words: [])]
        let tl = LyricsTimeline(document: LyricsDocument(trackID: "u", provider: .local, language: "en", isInstrumental: false,
                                                         lines: lines, quality: .estimated))
        func state(_ index: Int, _ t: Double) -> Float {
            let raster = LyricLineRaster.make(lines[index], fontSize: 40, maxWidth: 800, scale: 1)
            var u = LyricsLineUniforms(center: .zero, size: .zero, textureSize: .zero, expand: 0, opacity: 1, state: 0, rowTop: 0,
                                       rowHeight: 1, lyric: .zero, highlight: .zero, secondary: .zero)
            LyricsMetalRenderer.applyState(&u, line: lines[index], index: index, raster: raster, frame: tl.frame(at: t))
            return u.state
        }
        #expect(state(0, 3) == 0 && state(1, 3) == 1 && state(0, 6) == 0)
    }
}

@Suite struct ShipWallTests {
    /// Duvar 18° geriye eğik: merkez yerinde, üstteki satır uzakta (küçük ve merkeze yakın), alttaki yakında.
    @Test func tiltShrinksTheTopAndEnlargesTheBottom() {
        let h = 1000.0
        let center = ShipWall.project(SIMD2(0, 0), viewHeight: h, yaw: 0)
        #expect(abs(center.x) < 1e-9 && abs(center.y) < 1e-9)
        let top = ShipWall.project(SIMD2(300, -200), viewHeight: h, yaw: 0)        // sağ üst köşe
        let bottom = ShipWall.project(SIMD2(300, 200), viewHeight: h, yaw: 0)      // sağ alt köşe
        #expect(top.x < 300 && bottom.x > 300)                                    // perspektif
        #expect(-top.y < 200 && bottom.y > 200 * cos(ShipWall.tilt) - 1e-9)
        let flat = ShipWall.project(SIMD2(300, -200), viewHeight: h, yaw: 0, tilt: 0)
        #expect(abs(flat.x - 300) < 1e-9 && abs(flat.y + 200) < 1e-9)            // Hareketi Azalt: düz
    }

    /// Sallanma ±6°, 20 sn periyot; sağa dönünce sağ kenar uzaklaşır, sol yaklaşır.
    @Test func driftSwingsSixDegreesOverTwentySeconds() {
        let samples = stride(from: 0.0, through: 20.0, by: 0.05).map(ShipWall.yaw(at:))
        #expect(abs(samples.max()! - 6 * Double.pi / 180) < 1e-3)
        #expect(abs(samples.min()! + 6 * Double.pi / 180) < 1e-3)
        #expect(abs(ShipWall.yaw(at: 0) - ShipWall.yaw(at: 20)) < 1e-9)
        let yaw = ShipWall.yaw(at: 5)                                             // en sağ
        let right = ShipWall.project(SIMD2(400, 0), viewHeight: 1000, yaw: yaw)
        let left = ShipWall.project(SIMD2(-400, 0), viewHeight: 1000, yaw: yaw)
        #expect(abs(right.x) != abs(left.x))
    }

    @Test func wallShowsMoreLinesThanFisheyeAndFadesWithDepth() {
        #expect(ShipWall.visibleRange(position: 10, count: 40).count > FisheyeScroll.visibleRange(position: 10, count: 40).count)
        #expect(ShipWall.opacity(0) == 1 && ShipWall.opacity(ShipWall.visibleRadius) == 0)
        #expect(ShipWall.opacity(2) < ShipWall.opacity(1))
    }
}

@MainActor
@Suite struct FisheyeVisualIconTests {
    /// Bitmiş ama hâlâ odaktaki satırın simgesi tam parlaklıkta kalır; odaktan çıkınca %40.
    @Test func focusedPastLineKeepsIconLit() {
        let line = LyricLine(index: 0, start: 1, end: 3, text: "a b", words: [
            LyricWord(text: "a", start: 1, end: 2, quality: .estimated), LyricWord(text: "b", start: 2, end: 3, quality: .estimated),
        ])
        let tl = LyricsTimeline(document: LyricsDocument(trackID: "t", provider: .local, language: "en", isInstrumental: false,
                                                         lines: [line], quality: .estimated))
        let icon = LineIcon(wordIndex: 1, symbol: nil, emoji: "⭐")
        let after = tl.frame(at: 3.5)
        #expect(IconPop.state(icon, line: line, lineIndex: 0, frame: after, inFocus: true) == (IconPop.activeScale, 1))
        #expect(IconPop.state(icon, line: line, lineIndex: 0, frame: after) == (1, IconPop.pastOpacity))
        // Hareketi Azalt (M7-T7): pop yok, kelime söylenince doğrudan son boyut.
        let justSung = tl.frame(at: 2.01)
        #expect(IconPop.state(icon, line: line, lineIndex: 0, frame: justSung, reduceMotion: true) == (IconPop.activeScale, 1))
        #expect(IconPop.state(icon, line: line, lineIndex: 0, frame: justSung).0 < 0.5)
    }

    static func match(_ concept: String, _ symbol: String?, _ emoji: String) -> SymbolMatch {
        SymbolMatch(symbol: symbol, emoji: emoji, source: .seed, score: 1, concept: concept)
    }

    /// Satır başına en çok iki farklı kavram, kelime sırasıyla; "emoji tercih et" SF Symbol'ü bırakır.
    @Test func iconSetPicksFirstDistinctConcepts() {
        let heart = Self.match("heart", "heart.fill", "❤️"), rain = Self.match("rain", "cloud.rain.fill", "🌧️")
        let star = Self.match("star", "star.fill", "⭐")
        let set = LyricsIconSet.make(trackID: "t", matches: [[nil, heart, heart, rain, star], [], [nil]], preferEmoji: false)
        #expect(set.lines[0] == [LineIcon(wordIndex: 1, symbol: "heart.fill", emoji: "❤️"),
                                 LineIcon(wordIndex: 3, symbol: "cloud.rain.fill", emoji: "🌧️")])
        #expect(set.lines[1].isEmpty && set.lines[2].isEmpty && set.icons(forLine: 9).isEmpty)
        let emoji = LyricsIconSet.make(trackID: "t", matches: [[heart]], preferEmoji: true)
        #expect(emoji.lines[0][0].symbol == nil && emoji.lines[0][0].emoji == "❤️")
    }

    /// Pop: kelime söylenince 0'dan aşmalı yayla 1,2'ye (220 ms civarında tepe); geçmiş satır 1× %40; gelecek gizli.
    @Test func iconPopFollowsTheWord() {
        #expect(IconPop.popScale(0) == 0)
        let samples = stride(from: 0.0, through: 1.0, by: 0.005).map(IconPop.popScale)
        #expect(samples.max()! > 1.25 && samples.max()! < 1.45)          // aşma
        #expect(abs(IconPop.popScale(0.6) - 1.2) < 0.02)                 // yerleşti
        let tl = GPUSuites.VisualLyricsSnapshotTests.timeline
        let line = tl.lines[1]                                          // "Paper ships are sailing out" 5–7,6
        let icon = LineIcon(wordIndex: 1, symbol: "ferry.fill", emoji: "⛴️")   // "ships" 5,6
        #expect(IconPop.state(icon, line: line, lineIndex: 1, frame: tl.frame(at: 5.3)).opacity == 0)   // kelime gelmedi
        let popping = IconPop.state(icon, line: line, lineIndex: 1, frame: tl.frame(at: 5.7))
        #expect(popping.opacity == 1 && popping.scale > 0.5)
        #expect(IconPop.state(icon, line: line, lineIndex: 1, frame: tl.frame(at: 9.5)) == (1, 0.4))     // geçmiş
        #expect(IconPop.state(icon, line: line, lineIndex: 1, frame: tl.frame(at: 2.0)).opacity == 0)   // gelecek
    }

    /// Simge yuvaları satırla birlikte ortalanır ve son kelimeden sonra gelir; doku kaplamasına çizilmez.
    @Test func rasterReservesIconSlotsAfterTheWords() {
        let line = GPUSuites.VisualLyricsSnapshotTests.lines[1]
        let plain = LyricLineRaster.make(line, fontSize: 40, maxWidth: 900, scale: 1)
        let withIcons = LyricLineRaster.make(line, fontSize: 40, maxWidth: 900, scale: 1, iconSlots: 2)
        #expect(plain.icons.isEmpty && withIcons.icons.count == 2)
        #expect(withIcons.words.count == plain.words.count)
        #expect(withIcons.icons[0].x0 > withIcons.words.last!.x1 && withIcons.icons[1].x0 > withIcons.icons[0].x1)
        #expect(withIcons.width > plain.width)
        let first = withIcons.words.first!.x0, last = withIcons.icons.last!.x1
        #expect(abs((first + last) / 2 - Float(withIcons.width) / 2) < 2)          // birlikte ortalı
    }

    @Test func iconTexturesRasterizeSymbolsAndEmoji() throws {
        let symbol = try #require(IconTextures.rasterize(LineIcon(wordIndex: 0, symbol: "heart.fill", emoji: "❤️"), side: 64))
        #expect(symbol.1 && symbol.0.contains { $0 > 200 })               // beyaz şablon
        let emoji = try #require(IconTextures.rasterize(LineIcon(wordIndex: 0, symbol: nil, emoji: "🌧️"), side: 64))
        #expect(!emoji.1 && stride(from: 3, to: emoji.0.count, by: 4).contains { emoji.0[$0] > 200 })
        let missing = try #require(IconTextures.rasterize(LineIcon(wordIndex: 0, symbol: "no.such.symbol.x", emoji: "⭐"), side: 32))
        #expect(!missing.1)                                                // bulunamayan sembol → emoji
    }
}

extension GPUSuites {
@MainActor
@Suite(.serialized) struct FisheyeSnapshotTests {
    let snapshots = GPUSuites.VisualLyricsSnapshotTests()
    static let size = CGSize(width: 900, height: 400)

    func fisheye(at time: TimeInterval, reduceMotion: Bool = false) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        let image = renderer.renderImage(timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                         colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                         appearance: LyricsAppearance(fontSize: 44, maxWidth: 760, reduceMotion: reduceMotion),
                                         size: Self.size, scale: 1, background: SIMD3(0.35, 0.42, 0.5))
        return try #require(image)
    }

    /// Satır 1 ortada, "sailing" yumuşak dolguyla yarıda; üstte bitmiş satır 0, altta küçülen 2 ve 3; lens merkezde büyütür.
    @Test func settledMidLine() throws { try snapshots.assertSnapshot(try fisheye(at: 6.6), "fisheye-settled") }
    /// Satır 1'den 2'ye kayarken (yay ortası): iki satır arası, üst üste binme yok.
    @Test func midScroll() throws { try snapshots.assertSnapshot(try fisheye(at: 8.55), "fisheye-mid-scroll") }
    /// Uzun satır (iki sıra) ortada, ikinci sırada dolgu.
    @Test func longLineCentered() throws { try snapshots.assertSnapshot(try fisheye(at: 14.5), "fisheye-long") }
    /// Hareketi Azalt: lens yok, kayma yok.
    @Test func reduceMotionHasNoLens() throws { try snapshots.assertSnapshot(try fisheye(at: 8.55, reduceMotion: true), "fisheye-reduce-motion") }

    func ship(at time: TimeInterval, reduceMotion: Bool = false) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        let image = renderer.renderImage(style: .ship, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                         colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                         appearance: LyricsAppearance(fontSize: 44, maxWidth: 760, reduceMotion: reduceMotion),
                                         size: Self.size, scale: 1, background: SIMD3(0.35, 0.42, 0.5))
        return try #require(image)
    }

    /// Ship: eğik duvar, "sailing" 1,06 ölçekli ve parıltılı, geçmiş %90, gelecek %45; t = 6,6'da sallanma sağa yakın.
    @Test func shipSettled() throws { try snapshots.assertSnapshot(try ship(at: 6.6), "ship-settled") }
    /// Ship: satır 1'den 2'ye kayarken.
    @Test func shipMidScroll() throws { try snapshots.assertSnapshot(try ship(at: 8.55), "ship-mid-scroll") }
    static let icons = LyricsIconSet(trackID: "t", lines: [
        [LineIcon(wordIndex: 1, symbol: "ferry.fill", emoji: "⛴️")],                               // "gemiler"
        [LineIcon(wordIndex: 1, symbol: "ferry.fill", emoji: "⛴️"), LineIcon(wordIndex: 3, symbol: nil, emoji: "⛵")],
        [LineIcon(wordIndex: 3, symbol: "lightbulb.fill", emoji: "💡")],                         // "lights"
        [],
    ])

    func withIcons(_ style: LyricsStyle, at time: TimeInterval) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        let image = renderer.renderImage(style: style, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                         colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                         appearance: LyricsAppearance(fontSize: 44, maxWidth: 760),
                                         size: Self.size, scale: 1, background: SIMD3(0.35, 0.42, 0.5), icons: Self.icons)
        return try #require(image)
    }

    /// Fisheye + simgeler (eski Fisheye Visual): aktif satırda "ships" simgesi 1,2× (vurgu rengi), "sailing" emojisi pop
    /// ortasında; üstte geçmiş satırın simgesi %40; alttaki gelecek satırın simgesi gizli.
    @Test func fisheyeIconsActiveLine() throws { try snapshots.assertSnapshot(try withIcons(.fisheye, at: 6.5), "fisheye-icons-active") }
    /// Ship + simgeler: simgeler satırla aynı duvar düzleminde, satır sonunda.
    @Test func shipIconsActiveLine() throws { try snapshots.assertSnapshot(try withIcons(.ship, at: 6.5), "ship-icons-active") }
    /// Başka parçanın simgeleri çizilmez (Fisheye ile aynı görüntü değil, ama simgesiz).
    @Test func iconsOfAnotherTrackAreIgnored() throws {
        let renderer = try LyricsMetalRenderer()
        let tl = GPUSuites.VisualLyricsSnapshotTests.timeline
        let appearance = LyricsAppearance(fontSize: 44, maxWidth: 760)
        let other = LyricsIconSet(trackID: "other", lines: Self.icons.lines)
        let a = try #require(renderer.renderImage(style: .fisheye, timeline: tl, time: 6.5, colors: .fallback, appearance: appearance,
                                                  size: Self.size, background: SIMD3(0, 0, 0), icons: other))
        let b = try #require(renderer.renderImage(style: .fisheye, timeline: tl, time: 6.5, colors: .fallback, appearance: appearance,
                                                  size: Self.size, background: SIMD3(0, 0, 0)))
        #expect(a.dataProvider?.data as Data? == b.dataProvider?.data as Data?)
    }

    /// Ship, Hareketi Azalt: düz duvar, büyüme ve parıltı yok.
    @Test func shipReduceMotion() throws { try snapshots.assertSnapshot(try ship(at: 6.6, reduceMotion: true), "ship-reduce-motion") }

    /// Kare başına GPU süresi < 2 ms (S6 ölçütü; lensin tam ekran ara dokusu yok). Sahne Modu boyutu, 2x, zemin açık.
    @Test(.realGPU) func gpuTimeAtStageSize() throws {
        let renderer = try LyricsMetalRenderer()
        let size = CGSize(width: 1728, height: 1117)
        let appearance = LyricsAppearance(fontSize: size.height * 0.07, maxWidth: size.width * 0.7, scrimOpacity: 0.35)
        var times: [Double] = []
        for i in 0..<30 {
            let result = try #require(renderer.renderTexture(timeline: GPUSuites.VisualLyricsSnapshotTests.timeline,
                                                             time: 5 + Double(i) * 0.05, colors: .fallback,
                                                             appearance: appearance, size: size, scale: 2))
            if i >= 5 { times.append(result.gpuSeconds) }                 // ilk kareler doku üretimini içerir
        }
        let median = times.sorted()[times.count / 2]
        #expect(median < 0.002, "GPU medyanı \(median * 1000) ms")
    }
}
}
