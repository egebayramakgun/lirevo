// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import NowPlaying
import Presentation
import SceneEngine
import SwiftUI
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct OnboardingTests {
    final class Log { var events: [String] = [] }

    func make(automation: [PlayerSource: AutomationStatus] = [:]) -> (OnboardingModel, Log, UserDefaults) {
        let name = "OnboardingTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let log = Log()
        let model = OnboardingModel(defaults: d, actions: .init(
            requestAutomation: { player in log.events.append("ask \(player.rawValue)"); return automation[player] ?? .granted },
            openAutomationSettings: { log.events.append("settings") },
            requestAudio: { log.events.append("audio") },
            selectScene: { log.events.append("scene \($0)") },
            setVisibility: { log.events.append("mode \($0.rawValue)") },
            finished: { log.events.append("finished") }))
        return (model, log, d)
    }

    /// Mutlu yol: izinler verildi, sahne ve görünürlük seçildi, bitince bir daha gösterilmez.
    @Test func happyPath() async {
        let (m, log, d) = make()
        #expect(OnboardingModel.needsOnboarding(d) && m.step == .welcome)
        m.next()
        await m.allow(.spotify)
        await m.allow(.music)
        #expect(m.players[.spotify] == .granted && m.players[.music] == .granted)
        m.next()
        m.allowAudio()
        #expect(m.audio == .requested)
        m.next()
        m.selectScene("builtin.club")
        m.setVisibility(.stageOnly)
        #expect(m.demoScene.id == "builtin.club")
        m.next()
        #expect(log.events == ["ask spotify", "ask music", "audio", "scene builtin.club", "mode stageOnly", "finished"])
        #expect(!OnboardingModel.needsOnboarding(d))
    }

    /// İzin reddi yolları (M7-T4 kabul ölçütü): reddedilen oynatıcı "Ayarları Aç"a döner, çalışmayan oynatıcı
    /// "aç ve tekrar dene" der, atlanan izin uyarıyla işaretlenir; hiçbiri ilerlemeyi engellemez.
    @Test func denialPaths() async {
        let (m, log, d) = make(automation: [.spotify: .denied, .music: .targetNotRunning])
        m.next()
        await m.allow(.spotify)
        await m.allow(.music)
        #expect(m.players[.spotify] == .denied && m.players[.music] == .notRunning)
        await m.allow(.spotify)                                       // reddedilmiş: istem yerine Ayarlar
        #expect(log.events.last == "settings")
        m.next()
        #expect(m.step == .audio && m.players[.spotify] == .denied)      // reddedilen "atlandı"ya dönmez
        m.next()                                                       // ses atlandı
        #expect(m.audio == .skipped && m.step == .scene)
        m.next()
        #expect(!OnboardingModel.needsOnboarding(d) && !log.events.contains("audio"))
    }

    /// "Şimdilik geç" önce aynı sayfada uyarıyı gösterir, sonra ilerletir; verilen izin "atlandı" olmaz.
    @Test func skipWarnsBeforeMovingOn() async {
        let (m, _, _) = make()
        m.next()
        await m.allow(.spotify)
        #expect(m.canSkip)
        m.skip()
        #expect(m.step == .automation && m.players[.music] == .skipped && m.players[.spotify] == .granted && !m.canSkip)
        m.skip()
        #expect(m.step == .audio)
        m.skip()
        #expect(m.step == .audio && m.audio == .skipped)
        m.next()
        #expect(m.step == .scene)
        m.back()
        #expect(m.step == .audio)
    }

    /// Hover demo sahnesini değiştirir; pencere 640×480 kuruluyor; demo sözleri telifsiz ve zamanlı.
    @Test func demoAndWindow() {
        let (m, _, _) = make()
        m.hoveredSceneID = "builtin.focus"
        #expect(!m.demoScene.lyrics.enabled)
        m.hoveredSceneID = nil
        #expect(m.demoScene.id == LirevoScene.defaultID)
        #expect(DemoLyrics.timeline.lines.count == DemoLyrics.lines.count && DemoLyrics.timeline.lines.allSatisfy { !$0.words.isEmpty })
        let view = NSHostingView(rootView: OnboardingView(model: m))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize == CGSize(width: 640, height: 480))
    }
}
