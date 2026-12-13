// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Presentation
import Rendering
import SceneEngine
import SwiftUI
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct MenuScenesTests {
    func defaults() -> UserDefaults {
        let name = "MenuScenesTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func store(_ d: UserDefaults, bus: EventBus = EventBus()) -> SceneStore {
        SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "menu-scenes-\(UUID().uuidString)"), defaults: d, eventBus: bus)
    }

    /// Sahne canlı ayarlara yazılır (Kulüp: Ship, kalın ışık, müzik senkronu).
    @Test func applierWritesLiveSettings() {
        let d = defaults()
        SceneApplier.write(LirevoScene.club, to: d)
        #expect(d.string(forKey: "lyrics.style") == "ship" && d.string(forKey: "rim.animation") == "musicSync")
        #expect(d.double(forKey: "rim.thickness") == 40 && d.double(forKey: "rim.glow") == 80 && d.double(forKey: "motion.beatWeight") == 1)
        #expect(d.bool(forKey: "rim.enabled") && d.bool(forKey: "lyrics.enabled"))
        #expect(d.string(forKey: SceneApplier.appliedKey) == "builtin.club")
        SceneApplier.write(LirevoScene.focus, to: d)
        #expect(!d.bool(forKey: "lyrics.enabled") && d.string(forKey: "rim.animation") == "idle")
    }

    /// Açılışta sahne bir kez uygulanır; sonra menüdeki geçersiz kılmalar korunur. Sahne seçilince yeniden uygulanır.
    @Test func applierKeepsOverridesUntilSceneChanges() async throws {
        let d = defaults(), bus = EventBus()
        let s = store(d, bus: bus)
        let applier = SceneApplier(store: s, defaults: d, eventBus: bus)
        var applied = 0
        applier.onApplied = { applied += 1 }
        applier.start()
        defer { applier.stop() }
        try await waitFor { applied == 1 }
        #expect(d.string(forKey: "lyrics.style") == "fisheye")              // Sinema varsayılan
        d.set("visual", forKey: "lyrics.style")                               // menüden geçersiz kılma

        let again = SceneApplier(store: s, defaults: d, eventBus: EventBus())
        again.start()
        defer { again.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(d.string(forKey: "lyrics.style") == "visual")               // yeniden açılış korur

        try await s.setActive(id: "builtin.quiet")
        try await waitFor { applied == 2 }
        #expect(d.string(forKey: "rim.animation") == "breathe")
    }

    /// Hızlı geçişler ve stil seçici ayarları yazar ve denetleyicilere haber verir.
    @Test func quickTogglesWriteSettings() async throws {
        let d = defaults()
        let state = MenuSceneState(store: store(d), defaults: d)
        var changes = 0
        state.onChange = { changes += 1 }
        state.setRim(false)
        state.setLyrics(false)
        state.setStyle(.ship)
        #expect(!d.bool(forKey: "rim.enabled") && !d.bool(forKey: "lyrics.enabled") && d.string(forKey: "lyrics.style") == "ship")
        try await waitFor { !state.scenes.isEmpty }
        #expect(!state.cardOn)                                                 // Sinema: masaüstünde kart yok
        state.setCard(true)
        #expect(d.string(forKey: CardSettings.showKey) == "always" && state.cardOn)
        state.setCard(false)
        #expect(d.string(forKey: CardSettings.showKey) == "lockedAndStage" && !state.cardOn)  // Sinema'nın değeri
        #expect(changes == 5 && state.scenes.count == 4)
    }

    /// Sahne seçilince düğmeler ve stil hemen o sahneyi gösterir (ayarlar yazılmadan önce; M7-T2 elle test bulgusu).
    @Test func selectShowsSceneImmediately() {
        let d = defaults()
        let state = MenuSceneState(store: store(d), defaults: d)
        state.select(.club)
        #expect(state.activeID == "builtin.club" && state.style == .ship && state.rimOn && state.lyricsOn)
        state.select(.focus)
        #expect(state.style == .visual && !state.lyricsOn)
    }

    /// Panel genişliği sabit kalır: sahne şeridi ve stil seçici, seçim ne olursa olsun 340 pt'yi aşmaz (M7-T2 elle test).
    @Test func sectionFitsPanelWidth() async throws {
        let d = defaults()
        let state = MenuSceneState(store: store(d), defaults: d)
        try await waitFor { state.scenes.count == 4 }
        for style in [LirevoScene.Lyrics.Style.ship, .fisheye, .fisheyeVisual, .visual] {
            state.setStyle(style)
            let view = NSHostingView(rootView: MenuSceneSection(state: state, palette: nil))
            view.layoutSubtreeIfNeeded()
            #expect(view.fittingSize.width <= MenuPanelView.width + 0.5, "\(style): \(view.fittingSize.width)")
        }
    }

    /// Işık ve sözler kapatılınca çalsa da gizli; geometri değişince ışık yeniden kurulur.
    @Test func controllersFollowEnabledAndGeometry() {
        let d = defaults()
        let overlay = OverlayController(eventBus: EventBus(), idleDelay: .seconds(30), defaults: d)
        defer { overlay.stop() }
        overlay.playbackChanged(.playing)
        #expect(overlay.rim.isVisible)
        d.set(false, forKey: "rim.enabled")
        overlay.reloadMotionPreferences()
        #expect(!overlay.rim.isVisible)
        d.set(true, forKey: "rim.enabled")
        d.set(40.0, forKey: "rim.thickness")
        d.set(50.0, forKey: "rim.intensity")
        overlay.reloadMotionPreferences()
        #expect(overlay.rim.isVisible && overlay.params.thickness == 40 && overlay.params.intensity == 0.5)

        let lyrics = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, defaults: d, reduceMotion: { false })
        defer { lyrics.stop() }
        lyrics.trackChanged("A")
        lyrics.playbackChanged(.playing, trackID: "A")
        lyrics.lyricsReady(LyricsOverlayControllerTests.document("A"))
        #expect(lyrics.windows.isVisible)
        d.set(false, forKey: "lyrics.enabled")
        lyrics.reloadStyle()
        #expect(!lyrics.windows.isVisible)
    }

    func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}
