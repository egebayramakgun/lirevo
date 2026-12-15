// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Palette
import Rendering
import SceneEngine
import Testing
@testable import Lirevo

/// M7-T7: Kontrastı Artır ve Hareketi Azalt uygulamaya ulaşıyor.
@MainActor
@Suite(.serialized) struct AccessibilityTests {
    final class Flag { var on: Bool; init(_ on: Bool) { self.on = on } }

    @Test func increaseContrastStrengthensLyrics() {
        let contrast = Flag(false)
        let c = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, defaults: freshDefaults(), reduceMotion: { false },
                                        increaseContrast: { contrast.on })
        defer { c.stop() }
        c.apply(.fallback)
        let normal = c.model.colors
        #expect(c.model.appearance.scrimOpacity == LyricsOverlayController.scrimOpacity)
        contrast.on = true
        c.applyContrast()
        #expect(c.model.appearance.scrimOpacity == LyricsOverlayController.contrastScrimOpacity)
        let strong = c.model.colors
        #expect(strong.secondary == (normal.secondary + normal.lyric) / 2 && strong.lyric == normal.lyric)
        contrast.on = false
        c.applyContrast()
        #expect(c.model.colors == normal)
    }

    @Test func increaseContrastHalvesGlow() {
        let d = freshDefaults()
        d.set(60.0, forKey: "rim.glow")
        let contrast = Flag(true)
        let overlay = OverlayController(eventBus: EventBus(), renderer: nil, defaults: d, reduceMotion: { false }, increaseContrast: { contrast.on })
        defer { overlay.stop() }
        overlay.reloadMotionPreferences()
        #expect(overlay.params.glow == 30)
        contrast.on = false
        overlay.reloadMotionPreferences()
        #expect(overlay.params.glow == 60)
    }

    @Test func reduceMotionMakesLightStatic() {
        let overlay = OverlayController(eventBus: EventBus(), renderer: nil, defaults: freshDefaults(), reduceMotion: { true })
        defer { overlay.stop() }
        #expect(overlay.motion.mode == .idle)
    }
}
