// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Lyrics
import Testing
@testable import Rendering

/// M7S-T3: Takımyıldız — yerleşim (çakışmasız, soldan sağa, alana sığma), kare durumu ve Metal snapshot'ları.
@MainActor
struct ConstellationTests {
    static var lines: [LyricLine] { GPUSuites.VisualLyricsSnapshotTests.lines }

    @Test func styleSetting() {
        #expect(LyricsStyle(setting: "constellation") == .constellation && LyricsStyle.constellation.isMetal)
        #expect(LyricsStyle.constellation.isWordStyle)
    }

    static func widths(_ count: Int) -> [Double] { (0..<count).map { 80 + Double(($0 * 37) % 90) } }

    /// Hiçbir düğüm, aktif boyuyla bile, önceki düğümlerin geride kalmış kutusuna değmez; okuma soldan sağa (sıra
    /// içinde x artar, yeni sıra altta başlar).
    @Test(arguments: [3, 6, 12, 20])
    func layoutHasNoOverlapAndReadsLeftToRight(count: Int) {
        let h = 60.0
        let widths = Self.widths(count)
        let result = ConstellationLayout.layout(line: 3, widths: widths, rowHeight: h, maxWidth: 900, maxHeight: 600)
        #expect(result.positions.count == count)
        let ps = ConstellationLayout.pastScale(wordCount: count)
        for i in 1..<count {
            for j in 0..<i {
                let p = result.positions[i], q = result.positions[j]
                let apart = abs(p.x - q.x) >= (widths[i] + widths[j] * ps) / 2 || abs(p.y - q.y) >= (h + h * ps) / 2
                #expect(apart, "\(i) ve \(j) çakışıyor")
            }
            let p = result.positions[i], q = result.positions[i - 1]
            if result.rowStarts.contains(i) {
                #expect(p.y > q.y + h, "\(i) yeni sıra altta değil")
            } else {
                #expect(p.x > q.x, "\(i) okuma sırasını bozuyor")
            }
        }
        #expect(result.fit > 0 && result.fit <= 1)
    }

    /// Aynı satır aynı yerleşimi verir (geri sarmada aynı görüntü); kısa satırda geride kalanlar daha büyük.
    @Test func layoutIsDeterministic() {
        let a = ConstellationLayout.layout(line: 1, widths: Self.widths(5), rowHeight: 60, maxWidth: 900, maxHeight: 600)
        let b = ConstellationLayout.layout(line: 1, widths: Self.widths(5), rowHeight: 60, maxWidth: 900, maxHeight: 600)
        #expect(a == b)
        #expect(ConstellationLayout.pastScale(wordCount: 2) > ConstellationLayout.pastScale(wordCount: 5))
    }

    /// Dar alanda uzun satır sığacak kadar küçülür.
    @Test func longLineFits() {
        let result = ConstellationLayout.layout(line: 0, widths: Self.widths(20), rowHeight: 60, maxWidth: 500, maxHeight: 200)
        #expect(result.fit < 1)
    }

    /// Kare durumu: başlamış kelimeler düğüm; aktif büyük, geride kalanlar küçük ve soluk; çizgiler uzar; nişangâh
    /// öncekinden aktife kayar.
    @Test func frameState() {
        let settled = ConstellationState.frames(lines: Self.lines, time: 7.1, reduceMotion: false)
        let f = try! #require(settled.last)
        #expect(f.line == 1 && f.nodes.map(\.word) == [0, 1, 2, 3])
        #expect(f.nodes.last!.isActive && f.nodes.last!.scale == 1)
        #expect(f.nodes.dropLast().allSatisfy { abs($0.scale - ConstellationLayout.pastScale) < 0.01 && $0.opacity < 0.7 })
        #expect(f.edges.count == 3 && f.edges.allSatisfy { $0.grow == 1 })
        #expect(f.reticle!.from == 2 && f.reticle!.to == 3 && abs(f.reticle!.progress - 1) < 0.01 && f.reticle!.opacity == 1)

        let moving = try! #require(ConstellationState.frames(lines: Self.lines, time: 6.47, reduceMotion: false).last)
        #expect(moving.edges.last!.grow > 0 && moving.edges.last!.grow < 1)
        #expect(moving.reticle!.progress > 0 && moving.reticle!.progress < 1)
    }

    /// Yeni satırda önceki takımyıldız kısa sürede söner.
    @Test func previousLineFades() {
        let during = ConstellationState.frames(lines: Self.lines, time: 9.1, reduceMotion: false)
        #expect(during.map(\.line) == [1, 2] && during[0].reticle == nil && during[0].nodes.allSatisfy { $0.opacity < 0.6 })
        #expect(ConstellationState.frames(lines: Self.lines, time: 9.5, reduceMotion: false).map(\.line) == [2])
    }

    /// Hareketi Azalt: çizgi uzaması, küçülme yayı ve nişangâh kayması yok; yalnız opaklık.
    @Test func reduceMotion() {
        let f = try! #require(ConstellationState.frames(lines: Self.lines, time: 6.47, reduceMotion: true).last)
        #expect(f.edges.allSatisfy { $0.grow == 1 } && f.reticle!.progress == 1)
        #expect(f.nodes.dropLast().allSatisfy { $0.scale == ConstellationLayout.pastScale })
        #expect(f.reticle!.opacity < 1 && f.edges.last!.opacity < 0.5)
    }
}

extension GPUSuites {
@MainActor
@Suite(.serialized) struct ConstellationSnapshotTests {
    let snapshots = GPUSuites.VisualLyricsSnapshotTests()
    static let size = CGSize(width: 900, height: 400)

    func constellation(at time: TimeInterval, reduceMotion: Bool = false, icons: LyricsIconSet? = nil) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        let image = renderer.renderImage(style: .constellation, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                         colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                         appearance: LyricsAppearance(fontSize: 36, maxWidth: 760, reduceMotion: reduceMotion),
                                         size: Self.size, scale: 1, background: SIMD3(0.35, 0.42, 0.5), icons: icons)
        return try #require(image)
    }

    /// Yerleşmiş: "Paper → ships → are" küçük düğümler çizgiyle bağlı, "sailing" büyük, üstünde nişangâh.
    @Test func settled() throws { try snapshots.assertSnapshot(try constellation(at: 7.1), "constellation-settled") }
    /// Geçiş: "sailing" doğuyor, çizgi uzuyor, nişangâh kayıyor.
    @Test func moving() throws { try snapshots.assertSnapshot(try constellation(at: 6.47), "constellation-moving") }
    /// Uzun satır: alt sıraya geçen zikzak, okuma soldan sağa.
    @Test func longLine() throws { try snapshots.assertSnapshot(try constellation(at: 15.6), "constellation-long") }
    /// Hareketi Azalt.
    @Test func reduceMotion() throws { try snapshots.assertSnapshot(try constellation(at: 7.1, reduceMotion: true), "constellation-reduce-motion") }
    /// Simgeler düğümün sağında.
    @Test func icons() throws {
        try snapshots.assertSnapshot(try constellation(at: 7.1, icons: GPUSuites.FisheyeSnapshotTests.icons), "constellation-icons")
    }

    /// Kare başına GPU süresi < 2 ms, Sahne Modu boyutunda (2x), uzun satırda.
    @Test func gpuTimeAtStageSize() throws {
        let renderer = try LyricsMetalRenderer()
        let size = CGSize(width: 1728, height: 1117)
        let appearance = LyricsAppearance(fontSize: size.height * 0.07, maxWidth: size.width * 0.7, scrimOpacity: 0.35)
        var times: [Double] = []
        for i in 0..<30 {
            let result = try #require(renderer.renderTexture(style: .constellation, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline,
                                                             time: 13.6 + Double(i) * 0.05, colors: .fallback,
                                                             appearance: appearance, size: size, scale: 2))
            if i >= 5 { times.append(result.gpuSeconds) }
        }
        let median = times.sorted()[times.count / 2]
        #expect(median < 0.002, "GPU medyanı \(median * 1000) ms")
    }
}
}
