// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Lyrics
import Testing
@testable import Rendering

/// M8-T1: Visual stil Metal yolu — SwiftUI ile aynı düzen (snapshot'lar `visual-metal-*`), geçiş ve imza.
extension GPUSuites {
@MainActor
@Suite(.serialized) struct VisualMetalSnapshotTests {
    let snapshots = GPUSuites.VisualLyricsSnapshotTests()

    func visual(at time: TimeInterval, icons: LyricsIconSet? = nil, reduceMotion: Bool = false) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        return try #require(renderer.renderImage(style: .visual, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                                 colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                                 appearance: LyricsAppearance(fontSize: 44, maxWidth: 760, reduceMotion: reduceMotion),
                                                 size: GPUSuites.VisualLyricsSnapshotTests.size, scale: 1,
                                                 background: SIMD3(0.35, 0.42, 0.5), icons: icons))
    }

    @Test func exactWordMidFill() throws { try snapshots.assertSnapshot(try visual(at: 2.2), "visual-metal-exact-mid") }
    @Test func estimatedSoftFill() throws { try snapshots.assertSnapshot(try visual(at: 6.6), "visual-metal-estimated-soft") }
    @Test func gapShowsUpcomingLine() throws { try snapshots.assertSnapshot(try visual(at: 8.7), "visual-metal-gap-upcoming") }
    @Test func longLineWrapsBalanced() throws { try snapshots.assertSnapshot(try visual(at: 14.5), "visual-metal-long-balanced") }
    @Test func icons() throws {
        try snapshots.assertSnapshot(try visual(at: 2.3, icons: GPUSuites.VisualLyricsSnapshotTests.icons), "visual-metal-icons")
    }
    /// Satır geçişi ortası: eski grup sönmüş, yeni grup alttan geliyor.
    @Test func transition() throws { try snapshots.assertSnapshot(try visual(at: 8.65), "visual-metal-transition") }

    @Test func transitionTiming() {
        let start = VisualMetalLayout.transition(elapsed: 0, reduceMotion: false)
        #expect(start.old?.alpha == 1 && start.new.alpha == 0)
        let mid = VisualMetalLayout.transition(elapsed: 0.06, reduceMotion: false)
        #expect(mid.old!.alpha < 1 && mid.old!.offset < 0 && mid.new.alpha == 0)
        let late = VisualMetalLayout.transition(elapsed: 1.5, reduceMotion: false)
        #expect(late.old == nil && abs(late.new.alpha - 1) < 0.01 && abs(late.new.offset) < 0.01)
        let rm = VisualMetalLayout.transition(elapsed: 0.2, reduceMotion: true)
        #expect(rm.new.offset == 0 && rm.new.alpha > 0 && rm.new.alpha < 1)
    }

    @Test(.realGPU) func gpuTimeAtStageSize() throws {
        let renderer = try LyricsMetalRenderer()
        let size = CGSize(width: 1728, height: 1117)
        let appearance = LyricsAppearance(fontSize: size.height * 0.07, maxWidth: size.width * 0.7, scrimOpacity: 0.35)
        var times: [Double] = []
        for i in 0..<30 {
            let result = try #require(renderer.renderTexture(style: .visual, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline,
                                                             time: 5.6 + Double(i) * 0.05, colors: .fallback,
                                                             appearance: appearance, size: size, scale: 2))
            if i >= 5 { times.append(result.gpuSeconds) }
        }
        #expect(times.sorted()[times.count / 2] < 0.002)
    }
}
}
