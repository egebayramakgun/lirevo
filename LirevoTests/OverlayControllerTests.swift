// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Lyrics
import Palette
import Platform
import Rendering
import SceneEngine
import NowPlaying
import Presentation
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct OverlayControllerTests {
    @Test func visibleWhilePlayingAndHiddenAfterIdleDelay() async throws {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .milliseconds(150), defaults: freshDefaults())
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        #expect(controller.rim.isVisible)
        #expect(controller.rim.allPanels.count == NSScreen.screens.count * 4)
        #expect(controller.screens.count == NSScreen.screens.count)
        let allActive = controller.screens.values.allSatisfy { $0.isActive }
        #expect(allActive)

        controller.playbackChanged(.paused)
        #expect(controller.rim.isVisible)          // hemen gizlenmez
        await waitUntil { !controller.rim.isVisible }
        #expect(!controller.rim.isVisible)
        #expect(controller.screens.values.allSatisfy { !$0.isActive })   // gizliyken çizim yok
    }

    @Test func resumingCancelsPendingHide() async throws {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .milliseconds(200), defaults: freshDefaults())
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        controller.playbackChanged(.paused)
        try await Task.sleep(for: .milliseconds(50))
        controller.playbackChanged(.playing)
        try await Task.sleep(for: .milliseconds(400))
        #expect(controller.rim.isVisible)
    }

    @Test func neverShownWithoutPlayback() {
        let controller = OverlayController(eventBus: EventBus(), defaults: freshDefaults())
        defer { controller.stop() }
        controller.playbackChanged(.stopped)
        #expect(!controller.rim.isVisible && controller.rim.panels.isEmpty)
    }

    @Test func paletteSetsRimColors() {
        let controller = OverlayController(eventBus: EventBus(), defaults: freshDefaults())
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        let palette = ResolvedPalette(
            lyric: OKLab(hex: "#FFFFFF")!, highlight: OKLab(hex: "#FF0000")!, secondary: OKLab(hex: "#888888")!,
            rimPrimary: OKLab(hex: "#FF0000")!, rimSecondary: OKLab(hex: "#0000FF")!)
        controller.apply(palette)
        #expect(controller.params.primary.x > 0.99 && controller.params.primary.y < 0.01)
        #expect(controller.params.secondary.z > 0.99)
        #expect(controller.motion.saturatedRed)     // #FF0000 doygun kırmızı → sıkı flaş eşiği
        #expect(controller.screens.values.allSatisfy { $0.params == controller.params })
    }

    private func defaults(_ values: [String: Any]) -> UserDefaults {
        let name = "OverlayControllerTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        for (k, v) in values { d.set(v, forKey: k) }
        return d
    }

    /// M6-T1: ışık sahne motorundan okur; motor paleti, kare hızını ve yalnız çalan parçanın sözlerini tutar.
    @Test func sceneEngineCollectsInputs() {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .seconds(30), defaults: freshDefaults(), position: { 2.2 })
        defer { controller.stop() }
        controller.apply(.fallback)
        #expect(controller.scene.palette == .fallback)
        controller.apply(PowerBudget(maxFramesPerSecond: 30, limitGlow: true, staticRim: false, reason: .battery))
        #expect(controller.scene.maxFramesPerSecond == 30)

        func document(_ id: String) -> LyricsDocument {
            LyricsDocument(trackID: id, provider: .local, language: "en", isInstrumental: false, lines: [
                LyricLine(index: 0, start: 1, end: 3, text: "a b", words: [
                    LyricWord(text: "a", start: 1, end: 2, quality: .estimated), LyricWord(text: "b", start: 2, end: 3, quality: .estimated),
                ]),
            ], quality: .estimated)
        }
        controller.trackChanged("A")
        controller.lyricsReady(document("B"))                       // başka parçanın sözü yok sayılır
        #expect(controller.scene.timeline?.document == nil)
        controller.lyricsReady(document("A"))
        #expect(controller.scene.frame(at: 1).lyrics?.wordIndex == 1)
        controller.trackChanged("C")
        #expect(controller.scene.timeline?.document == nil)
    }

    @Test func animationPreferenceSelectsMode() {
        let controller = OverlayController(eventBus: EventBus(), defaults: defaults(["rim.animation": "breathe", "rim.softFlash": true, "motion.beatWeight": 3.0]), reduceMotion: { false })
        defer { controller.stop() }
        #expect(controller.motion.mode == .breathe)
        #expect(controller.motion.softFlash)
        #expect(controller.motion.beatWeight == 1)
        let unlimited = OverlayController(eventBus: EventBus(), defaults: defaults(["rim.flashLimit": false]), reduceMotion: { false })
        defer { unlimited.stop() }
        #expect(!unlimited.motion.flashLimit)
        let fallback = OverlayController(eventBus: EventBus(), defaults: defaults(["rim.animation": "disco"]), reduceMotion: { false })
        defer { fallback.stop() }
        #expect(fallback.motion.mode == .musicSync && fallback.motion.beatWeight == 0.7)
        #expect(fallback.motion.softFlash && fallback.motion.flashLimit)          // varsayılan açık (docs/ui_ux_brief.md §6.3)
    }

    @Test func reduceMotionForcesIdle() {
        let controller = OverlayController(eventBus: EventBus(), defaults: defaults(["rim.animation": "musicSync"]), reduceMotion: { true })
        defer { controller.stop() }
        #expect(controller.motion.mode == .idle)
    }

    /// Sabit modda ekran saati çalışmaz; yalnız renk değişince bir kare çizilir. Moda geri dönünce saat başlar.
    @Test func idleModeDrawsOnlyOnChange() {
        let prefs = defaults(["rim.animation": "idle"])
        let controller = OverlayController(eventBus: EventBus(), defaults: prefs, reduceMotion: { false })
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        let lights = Array(controller.screens.values)
        #expect(!lights.isEmpty)
        #expect(lights.allSatisfy { $0.isActive && !$0.isTicking })
        let before = lights.map(\.frameCount)
        controller.apply(ResolvedPalette(
            lyric: OKLab(hex: "#FFFFFF")!, highlight: OKLab(hex: "#00FF00")!, secondary: OKLab(hex: "#888888")!,
            rimPrimary: OKLab(hex: "#00FF00")!, rimSecondary: OKLab(hex: "#FF00FF")!))
        #expect(zip(lights.map(\.frameCount), before).allSatisfy { $0 == $1 + 1 })
        prefs.set("musicSync", forKey: "rim.animation")
        controller.reloadMotionPreferences()
        #expect(lights.allSatisfy { $0.isTicking })
    }

    /// M4-T6: ekran değişince eski ışık durur, yenisi aynı animasyonla sürer; çıkarılan ekranın ışığı bırakılır.
    @Test func screenChangesReplaceLightsSeamlessly() throws {
        let controller = OverlayController(eventBus: EventBus(), defaults: defaults([:]), reduceMotion: { false })
        defer { controller.stop() }
        let a = ScreenDescriptor(id: 9201, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), backingScale: 2, isBuiltin: true)
        let b = ScreenDescriptor(id: 9202, frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440), backingScale: 1, isBuiltin: false)
        controller.rim.rebuild(for: [a])
        controller.playbackChanged(.playing)
        let first = try #require(controller.screens[a.id])
        #expect(first.isActive && first.geometry.cornerRadius == 10)

        controller.rim.rebuild(for: [a, b])                                   // tak
        let external = try #require(controller.screens[b.id])
        #expect(external.isActive && external.geometry.cornerRadius == 0 && external.geometry.screenSize == b.frame.size)
        #expect(controller.screens[a.id] === first)

        let resized = ScreenDescriptor(id: a.id, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), backingScale: 2, isBuiltin: true)
        controller.rim.rebuild(for: [resized, b])                             // çözünürlük
        let second = try #require(controller.screens[a.id])
        #expect(second !== first && !first.isActive && second.isActive)
        #expect(second.geometry.screenSize == resized.frame.size)

        controller.rim.rebuild(for: [resized])                                // çıkar
        #expect(controller.screens[b.id] == nil && !external.isActive)
        #expect(controller.screens.count == 1 && controller.rim.allPanels.count == 4)
    }

    /// M4-T7: pilde 30 fps; ekranlar uyurken hiç çizim yok; termal kısıtlamada ışık sabit.
    @Test func powerBudgetAndScreenSleepControlDrawing() async throws {
        let controller = OverlayController(eventBus: EventBus(), defaults: defaults([:]), reduceMotion: { false })
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        let lights = Array(controller.screens.values)
        try #require(!lights.isEmpty)
        #expect(lights.allSatisfy { $0.requestedFrameRate == 60 })

        controller.apply(PowerBudget.battery)
        #expect(lights.allSatisfy { $0.maxFramesPerSecond == 30 && $0.requestedFrameRate == 30 })

        controller.setScreensAsleep(true)
        #expect(lights.allSatisfy { !$0.isActive && !$0.isTicking })
        let before = lights.map(\.frameCount)
        controller.apply(ResolvedPalette(
            lyric: OKLab(hex: "#FFFFFF")!, highlight: OKLab(hex: "#00FF00")!, secondary: OKLab(hex: "#888888")!,
            rimPrimary: OKLab(hex: "#00FF00")!, rimSecondary: OKLab(hex: "#FF00FF")!))
        try await Task.sleep(for: .milliseconds(300))
        #expect(lights.map(\.frameCount) == before, "ekran uyurken çizim yapıldı")
        controller.setScreensAsleep(false)
        #expect(lights.allSatisfy { $0.isActive && $0.isTicking })

        controller.apply(PowerBudget.thermal)
        #expect(controller.motion.mode == .idle && controller.motion.limitGlow)
        #expect(lights.allSatisfy { !$0.isTicking })
        controller.apply(PowerBudget.ac)
        #expect(controller.motion.mode == .musicSync && !controller.motion.limitGlow)
        #expect(lights.allSatisfy { $0.isTicking && $0.requestedFrameRate == 60 })
    }

    @Test func missingMetalDegradesWithoutCrashing() async {
        let controller = OverlayController(eventBus: EventBus(), renderer: nil, defaults: freshDefaults())
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        #expect(controller.rim.allPanels.isEmpty)
        #expect(controller.health.health == .unavailable(reason: "metal"))
    }
}
