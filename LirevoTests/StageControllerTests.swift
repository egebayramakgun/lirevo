// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Presentation
import Rendering
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct StageControllerTests {
    func make() -> (StageController, UserDefaults) {
        let name = "StageControllerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let bus = EventBus()
        let nowPlaying = NowPlayingModel(arbiter: SourceArbiter(sources: [], clock: PlaybackClock(), eventBus: bus),
                                         clock: PlaybackClock(), eventBus: bus, defaults: defaults)
        return (StageController(lyrics: LyricsPresentationModel(), nowPlaying: nowPlaying, defaults: defaults), defaults)
    }

    /// Her ekranda bir tam ekran pencere, ışığın bir altında; bilgi bir kez gösterilir; açılış/kapanış bildirilir.
    @Test func opensOnEveryScreenBelowTheRim() {
        let (stage, defaults) = make()
        var changes: [Bool] = []
        stage.onActiveChange = { changes.append($0) }
        stage.open()
        defer { stage.stop() }
        #expect(stage.isActive && stage.windowCount == NSScreen.screens.count)
        let rimLevel = OverlayWindowManager.Layer.rim.level
        #expect(stage.stageWindows.allSatisfy { $0.level.rawValue == rimLevel.rawValue - 1 && $0.sharingType == .none })
        #expect(stage.stageWindows.first?.frame == NSScreen.screens.first?.frame)
        #expect(defaults.bool(forKey: StageController.infoShownKey))
        stage.open()                                                   // tekrar açmak zararsız
        #expect(stage.windowCount == NSScreen.screens.count)
        stage.close()
        #expect(!stage.isActive && changes == [true, false])
    }

    /// Kapanış: herhangi bir tuş ya da 48 pt üzeri fare hareketi; küçük hareket kapatmaz.
    @Test func inputCloses() throws {
        let (stage, _) = make()
        stage.open()
        stage.setStartMouse(CGPoint(x: 100, y: 100))
        stage.mouseMoved(to: CGPoint(x: 120, y: 125))
        #expect(stage.isActive)
        stage.mouseMoved(to: CGPoint(x: 150, y: 100))
        #expect(!stage.isActive)

        stage.open()
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        stage.handle(key)
        #expect(!stage.isActive)
        stage.toggle()
        #expect(stage.isActive)
        stage.toggle()
        #expect(!stage.isActive)
    }
}
