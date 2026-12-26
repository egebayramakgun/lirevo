// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Lyrics
import Testing
import simd
@testable import Rendering

/// M7S-T3: Takımyıldız — yerleşim (çakışmasız, soldan sağa, alana sığma), kare durumu ve Metal snapshot'ları.
@MainActor
struct ConstellationTests {
    static var lines: [LyricLine] { GPUSuites.VisualLyricsSnapshotTests.lines }

    @Test func styleSetting() {
        #expect(LyricsStyle(setting: "constellation") == .constellation && LyricsStyle.constellation.isMetal)
        #expect(LyricsStyle.constellation.isWordStyle)
    }

    /// Kümeler: satırlar 18 düğüme kadar birikir, satır bölünmez; uzun aradan sonra yeni küme.
    @Test func clusters() {
        #expect(ConstellationLayout.clusters(Self.lines) == [0, 0, 0, 1])           // 4 + 5 + 4, sonra 12 (25 > 18)
        var spaced = Self.lines
        spaced[1] = GPUSuites.VisualLyricsSnapshotTests.line(1, 10, [("Paper", 10, 10.6), ("ships", 10.6, 11)], quality: .exact)
        #expect(ConstellationLayout.clusters(Array(spaced.prefix(2))) == [0, 1])  // 4,2 sn → 10 sn: uzun ara
    }

    static func sizes(_ count: Int, seed: Int) -> (labels: [SIMD2<Double>], heroes: [SIMD2<Double>]) {
        let heroes = (0..<count).map { SIMD2(120 + Double((($0 + seed) * 53) % 160), 76.0) }
        return (heroes.map { $0 * ConstellationLayout.labelScale }, heroes)
    }

    /// Yerleşim: alan içinde, kararlı; etiketler birbirine binmiyor, ardışık yıldızlar arasında görünür çizgi var.
    @Test(arguments: [4, 9, 13, 18])
    func layoutSpreadsWithoutOverlap(count: Int) {
        let area = SIMD2(1500.0, 800.0)
        let (labels, heroes) = Self.sizes(count, seed: count)
        let result = ConstellationLayout.layout(seed: count, labels: labels, heroes: heroes, area: area)
        #expect(result == ConstellationLayout.layout(seed: count, labels: labels, heroes: heroes, area: area))
        let positions = result.positions
        #expect(positions.count == count)
        #expect(positions.allSatisfy { abs($0.x) <= area.x / 2 && abs($0.y) <= area.y / 2 })
        let labelHeight = labels.map(\.y).max()!
        func box(_ i: Int) -> SIMD2<Double> {
            positions[i] + ConstellationLayout.textOffset(size: labels[i], labelHeight: labelHeight, markerRadius: 0, grow: 0)
        }
        for i in 0..<count {
            for j in 0..<i {
                let d = abs(box(i) - box(j)) - (labels[i] + labels[j]) / 2
                #expect(max(d.x, d.y) > 0, "\(i) ve \(j) etiketleri çakışıyor")
            }
            if i > 0 { #expect(simd_length(positions[i] - positions[i - 1]) > labelHeight * 2, "\(i) öncekine çok yakın") }
        }
    }

    /// Ek bağlantılar: ardışık olmayan yıldızlar arasında, geriye doğru; yıldız başına en çok 3 çizgi (zincir dahil).
    @Test func extraLinksFormShapes() {
        let (labels, heroes) = Self.sizes(18, seed: 18)
        let result = ConstellationLayout.layout(seed: 18, labels: labels, heroes: heroes, area: SIMD2(1500, 800))
        #expect(!result.links.isEmpty)
        var degree = [Int](repeating: 0, count: 18)
        for i in 1..<18 { degree[i] += 1; degree[i - 1] += 1 }
        for link in result.links {
            #expect(link.from < link.to - 1)
            degree[link.from] += 1
            degree[link.to] += 1
        }
        #expect(degree.allSatisfy { $0 <= ConstellationLayout.maxDegree })
    }

    /// Kare durumu: kümenin başlamış kelimeleri düğüm; aktif büyük, geride kalanlar etiket boyunda (satır sonu daha
    /// büyük), önceki satırlarınki daha soluk; çizgiler uzar; nişangâh öncekinden aktife kayar.
    @Test func frameState() throws {
        let clusters = ConstellationLayout.clusters(Self.lines)
        let f = try #require(ConstellationState.frames(lines: Self.lines, clusters: clusters, time: 7.1, reduceMotion: false).last)
        #expect(f.cluster == 0 && f.words.count == 13 && f.nodes.count == 8)       // satır 0'ın 4'ü + satır 1'in 4'ü
        #expect(f.nodes.last!.isActive && f.nodes.last!.scale == 1)
        #expect(abs(f.nodes[3].scale - ConstellationLayout.anchorScale) < 0.01)     // "çıkar": satır sonu
        #expect(abs(f.nodes[5].scale - ConstellationLayout.labelScale) < 0.01)
        #expect(f.nodes[0].opacity < f.nodes[5].opacity)                            // önceki satır daha soluk
        #expect(f.edges.count == 7 && f.edges.allSatisfy { $0.grow == 1 })
        #expect(f.reticle!.from == 6 && f.reticle!.to == 7 && abs(f.reticle!.progress - 1) < 0.01)

        let moving = try #require(ConstellationState.frames(lines: Self.lines, clusters: clusters, time: 6.47, reduceMotion: false).last)
        #expect(moving.edges.last!.grow > 0 && moving.edges.last!.grow < 1)
        #expect(moving.reticle!.progress > 0 && moving.reticle!.progress < 1)
    }

    /// Yeni kümede önceki takımyıldız yarım saniyede söner.
    @Test func previousClusterFades() {
        let clusters = ConstellationLayout.clusters(Self.lines)
        let during = ConstellationState.frames(lines: Self.lines, clusters: clusters, time: 12.1, reduceMotion: false)
        #expect(during.map(\.cluster) == [0, 1] && during[0].reticle == nil && during[0].nodes.allSatisfy { $0.opacity < 0.8 })
        #expect(ConstellationState.frames(lines: Self.lines, clusters: clusters, time: 12.6, reduceMotion: false).map(\.cluster) == [1])
        // Aynı küme içinde satır değişince ağ kalır.
        #expect(ConstellationState.frames(lines: Self.lines, clusters: clusters, time: 9.05, reduceMotion: false).map(\.cluster) == [0])
    }

    /// Hareketi Azalt: çizgi uzaması, küçülme yayı ve nişangâh kayması yok; yalnız opaklık.
    @Test func reduceMotion() throws {
        let clusters = ConstellationLayout.clusters(Self.lines)
        let f = try #require(ConstellationState.frames(lines: Self.lines, clusters: clusters, time: 6.47, reduceMotion: true).last)
        #expect(f.edges.allSatisfy { $0.grow == 1 } && f.reticle!.progress == 1)
        #expect(f.nodes.dropLast().allSatisfy { $0.scale < 0.5 })
        #expect(f.reticle!.opacity < 1 && f.edges.last!.opacity < ConstellationState.edgeOpacity)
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

    /// Yerleşmiş: satır 0 ve 1'in kelimeleri yıldız ve etiket, çizgilerle bağlı; "sailing" büyük, yıldızında nişangâh.
    @Test func settled() throws { try snapshots.assertSnapshot(try constellation(at: 7.1), "constellation-settled") }
    /// Geçiş: "sailing" doğuyor, çizgi uzuyor, nişangâh kayıyor.
    @Test func moving() throws { try snapshots.assertSnapshot(try constellation(at: 6.47), "constellation-moving") }
    /// Dolu küme: üç satırın 13 kelimesi, kesişen çizgiler; "lights" aktif.
    @Test func fullCluster() throws { try snapshots.assertSnapshot(try constellation(at: 10.8), "constellation-full") }
    /// Uzun satır kendi kümesinde (12 kelime).
    @Test func longLine() throws { try snapshots.assertSnapshot(try constellation(at: 15.6), "constellation-long") }
    /// Sahne Modu boyutu: geniş alana yayılan harita.
    @Test func stageSize() throws {
        let renderer = try LyricsMetalRenderer()
        let size = CGSize(width: 1440, height: 900)
        let image = try #require(renderer.renderImage(style: .constellation, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline,
                                                      time: 10.8, colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                                      appearance: LyricsAppearance(fontSize: 63, maxWidth: 1000),
                                                      size: size, scale: 1, background: SIMD3(0.35, 0.42, 0.5)))
        try snapshots.assertSnapshot(image, "constellation-stage")
    }
    /// Hareketi Azalt.
    @Test func reduceMotion() throws { try snapshots.assertSnapshot(try constellation(at: 7.1, reduceMotion: true), "constellation-reduce-motion") }
    /// Simgeler düğümün sağında.
    @Test func icons() throws {
        try snapshots.assertSnapshot(try constellation(at: 7.1, icons: GPUSuites.FisheyeSnapshotTests.icons), "constellation-icons")
    }

    /// Kare başına GPU süresi < 2 ms, Sahne Modu boyutunda (2x), uzun satırda.
    @Test(.realGPU) func gpuTimeAtStageSize() throws {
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
