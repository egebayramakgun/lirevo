// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI
import Testing
@testable import Rendering

/// M7-T1: cam kart düzeni (kompakt, geniş, kontrolsüz) ve iki zemin. Görüntüler `Snapshots/card-*.png`.
/// `ImageRenderer` `NSVisualEffectView` bulanıklığını çizmez; düzen, kenar ve içerik karşılaştırılır.
extension GPUSuites.VisualLyricsSnapshotTests {
    static func cover() -> NSImage {
        NSImage(size: NSSize(width: 120, height: 120), flipped: false) { rect in
            NSGradient(colors: [.systemPink, .systemIndigo])?.draw(in: rect, angle: 45)
            return true
        }
    }

    func card(_ size: GlassCardView.Size, controls: Bool = true, playing: Bool = true, fallback: Bool) throws -> CGImage {
        GlassCardView.drawsVisualEffect = false
        defer { GlassCardView.drawsVisualEffect = true }
        let view = GlassCardView(content: .init(title: "Kağıttan Gemiler", artist: "Lirevo Test Ensemble", artwork: Self.cover(),
                                                isPlaying: playing),
                                 size: size, showsControls: controls, forceFallback: fallback, progress: { 0.42 })
        let renderer = ImageRenderer(content: view.padding(20).background(Color(.sRGB, red: 0.2, green: 0.25, blue: 0.32)))
        renderer.scale = 1
        renderer.isOpaque = true
        return try #require(renderer.cgImage)
    }

    @Test func cardCompactFallback() throws { try assertSnapshot(try card(.compact, fallback: true), "card-compact-fallback") }
    @Test func cardWideFallback() throws { try assertSnapshot(try card(.wide, playing: false, fallback: true), "card-wide-fallback") }
    @Test func cardWithoutControls() throws { try assertSnapshot(try card(.compact, controls: false, fallback: true), "card-compact-nocontrols") }
    @Test func cardGlass() throws { try assertSnapshot(try card(.compact, fallback: false), "card-compact-glass") }

    /// Boyutlar belgeyle aynı (360×96, 420×132; çerçeve 20 pt dolgu).
    @Test func cardDimensions() throws {
        let compact = try card(.compact, fallback: true), wide = try card(.wide, fallback: true)
        #expect(compact.width == 400 && compact.height == 136)
        #expect(wide.width == 460 && wide.height == 172)
    }
}
