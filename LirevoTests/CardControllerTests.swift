// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Presentation
import Rendering
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct CardControllerTests {
    func defaults() -> UserDefaults {
        let name = "CardControllerTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func settingsAndFrame() {
        let d = defaults()
        #expect(CardSettings(defaults: d) == CardSettings())                  // lockedAndStage, alt orta, kompakt, kontroller
        d.set("always", forKey: CardSettings.showKey)
        d.set("bottomRight", forKey: CardSettings.positionKey)
        d.set("wide", forKey: CardSettings.sizeKey)
        d.set(false, forKey: CardSettings.controlsKey)
        let s = CardSettings(defaults: d)
        #expect(s.show == .always && s.position == .bottomRight && s.size == .wide && !s.controls)
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        #expect(s.frame(in: screen) == CGRect(x: 1728 - 420 - 24, y: 48, width: 420, height: 132))
        var center = CardSettings()
        center.position = .bottomCenter
        #expect(center.frame(in: screen).midX == 864)
    }

    /// Masaüstü kartı yalnız izin varken görünür; ayar değişince yeniden kurulur.
    @Test func panelFollowsPolicy() {
        let d = defaults()
        let bus = EventBus()
        let model = NowPlayingModel(arbiter: SourceArbiter(sources: [], clock: PlaybackClock(), eventBus: bus),
                                    clock: PlaybackClock(), eventBus: bus, defaults: d)
        let card = CardController(nowPlaying: model, defaults: d)
        #expect(!card.isVisible)
        card.allowed = true
        #expect(card.isVisible)
        d.set("wide", forKey: CardSettings.sizeKey)
        card.reloadSettings()
        #expect(card.isVisible && card.settings.size == .wide)
        card.allowed = false
        #expect(!card.isVisible)
        #expect(model.progress() == 0)                                         // parça yok
    }
}
