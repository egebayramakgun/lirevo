// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Lyrics
import Testing
@testable import Rendering

/// M7S-T2: Kolaj stili — yığın ayarı, kelime açısı/eğikliği, şerit renkleri ve Metal snapshot'ları.
@MainActor
struct CollageTests {
    static var lines: [LyricLine] { GPUSuites.VisualLyricsSnapshotTests.lines }

    @Test func styleSetting() {
        #expect(LyricsStyle(setting: "collage") == .collage && LyricsStyle.collage.isMetal && LyricsStyle.collage.isWordStyle)
        #expect(!LyricsStyle.fisheye.isWordStyle && LyricsStyle.focus.isWordStyle && LyricsStyle.constellation.isWordStyle)
    }

    /// Yığında en çok 3 kelime: odak + iki önceki; bulanıklık yok.
    @Test func stackHoldsThreeWords() {
        let items = FocusStack.items(lines: Self.lines, time: 7.5, reduceMotion: false, config: .collage)   // "out" odakta
        #expect(items.map(\.word) == [2, 3, 4])
        #expect(items.allSatisfy { $0.motion == 0 })
        let punch = FocusStack.items(lines: Self.lines, time: 7.25, reduceMotion: false, config: .collage).last!
        #expect(punch.word == 4 && punch.punch > 1 && punch.punch <= 1.14)
    }

    /// Açı ±2–6°, iki yöne de; eğiklik bazı kelimelerde; hepsi kelimeden türetilir (aynı kelime aynı açı).
    @Test func rotationAndSkewAreDeterministic() {
        let angles = (0..<40).map { CollageStack.rotation(line: 3, word: $0) * 180 / Double.pi }
        #expect(angles.allSatisfy { abs($0) >= 2 && abs($0) <= 6 })
        #expect(angles.contains { $0 < 0 } && angles.contains { $0 > 0 })
        let skews = (0..<40).map { CollageStack.skew(line: 3, word: $0) }
        #expect(skews.contains(0) && skews.contains { $0 != 0 })
        #expect(CollageStack.rotation(line: 1, word: 2) == CollageStack.rotation(line: 1, word: 2))
    }

    /// Şerit pastel; üstündeki yazı okunur (≥ 4,5:1): açık şeritte koyu mürekkep, koyu şeritte söz rengi.
    @Test func inkContrastOnBand() {
        func contrast(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let la = CollageStack.luminance(a), lb = CollageStack.luminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        let lyric = SIMD3(0.96, 0.96, 0.97)
        for highlight in [SIMD3(1, 0.42, 0.6), SIMD3(0.98, 0.95, 0.9), SIMD3(0.2, 0.3, 0.9), SIMD3(0.1, 0.1, 0.1)] {
            let band = CollageStack.bandColor(highlight)
            let ink = CollageStack.ink(on: band, lyric: lyric)
            #expect(contrast(band, ink) >= 4.5, "vurgu \(highlight)")
        }
    }

    /// Kâğıt hissi için yazı en az kalın; daha kalın seçim korunur.
    @Test func weightIsAtLeastBold() {
        #expect(CollageStack.appearance(LyricsAppearance(fontWeight: .regular)).fontWeight == .bold)
        #expect(CollageStack.appearance(LyricsAppearance(fontWeight: .heavy)).fontWeight == .heavy)
    }
}

extension GPUSuites {
@MainActor
@Suite(.serialized) struct CollageSnapshotTests {
    let snapshots = GPUSuites.VisualLyricsSnapshotTests()
    static let size = CGSize(width: 900, height: 400)

    func collage(at time: TimeInterval, reduceMotion: Bool = false, icons: LyricsIconSet? = nil,
                 colors: LyricsColors = GPUSuites.VisualLyricsSnapshotTests.colors) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        let image = renderer.renderImage(style: .collage, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                         colors: colors,
                                         appearance: LyricsAppearance(fontSize: 36, maxWidth: 760, reduceMotion: reduceMotion),
                                         size: Self.size, scale: 1, background: SIMD3(0.35, 0.42, 0.5), icons: icons)
        return try #require(image)
    }

    /// Yerleşmiş: "sailing" pembe-krem şeritte koyu, eğik; "are" ve "ships" çıplak yukarıda.
    @Test func settled() throws { try snapshots.assertSnapshot(try collage(at: 7.1), "collage-settled") }
    /// Yapıştırma anı: "out" büyükçe gelir, "sailing" şeridi söner.
    @Test func slap() throws { try snapshots.assertSnapshot(try collage(at: 7.26), "collage-slap") }
    /// Hareketi Azalt: düz şerit, açı ve eğiklik yok.
    @Test func reduceMotion() throws { try snapshots.assertSnapshot(try collage(at: 7.1, reduceMotion: true), "collage-reduce-motion") }
    /// Monokrom kapak: vurgu sıcak beyaz → krem şerit, koyu yazı.
    @Test func monochrome() throws {
        let mono = LyricsColors(lyric: SIMD3(0.96, 0.96, 0.97), highlight: SIMD3(0.98, 0.95, 0.9), secondary: SIMD3(0.6, 0.6, 0.62))
        try snapshots.assertSnapshot(try collage(at: 7.1, colors: mono), "collage-mono")
    }
    /// Simgeler: "sailing" emojisi şeridin sağında.
    @Test func icons() throws {
        try snapshots.assertSnapshot(try collage(at: 7.1, icons: GPUSuites.FisheyeSnapshotTests.icons), "collage-icons")
    }

    /// Kare başına GPU süresi < 2 ms, Sahne Modu boyutunda (2x).
    @Test(.realGPU) func gpuTimeAtStageSize() throws {
        let renderer = try LyricsMetalRenderer()
        let size = CGSize(width: 1728, height: 1117)
        let appearance = LyricsAppearance(fontSize: size.height * 0.07, maxWidth: size.width * 0.7, scrimOpacity: 0.35)
        var times: [Double] = []
        for i in 0..<30 {
            let result = try #require(renderer.renderTexture(style: .collage, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline,
                                                             time: 5.6 + Double(i) * 0.05, colors: .fallback,
                                                             appearance: appearance, size: size, scale: 2))
            if i >= 5 { times.append(result.gpuSeconds) }
        }
        let median = times.sorted()[times.count / 2]
        #expect(median < 0.002, "GPU medyanı \(median * 1000) ms")
    }
}
}
