// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import NowPlaying
import Platform
import Presentation
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct VisibilityCoordinatorTests {
    final class Recorder { var outputs: [VisibilityOutput] = [] }

    func make(idle: Duration = .milliseconds(120)) -> (VisibilityCoordinator, Recorder, UserDefaults) {
        let name = "VisibilityCoordinatorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let recorder = Recorder()
        let c = VisibilityCoordinator(eventBus: EventBus(), defaults: defaults, idleDelay: idle) { recorder.outputs.append($0) }
        return (c, recorder, defaults)
    }

    /// Çalma, kilit, uyku ve boşta kalma hedeflerin iznini değiştirir; aynı sonuç tekrar uygulanmaz.
    @Test func eventsDriveOutputs() async throws {
        let (c, rec, _) = make()
        c.setPlaying(true)
        #expect(c.policy.state == .desktopVisible && rec.outputs.last?.rim == true && rec.outputs.last?.lyrics == true)
        let count = rec.outputs.count
        c.setPlaying(true)
        #expect(rec.outputs.count == count)                           // değişmedi

        c.update { $0.isLocked = true }
        #expect(c.policy.state == .lockFallback && rec.outputs.last == VisibilityOutput.none)
        c.update { $0.isLocked = false }
        #expect(c.policy.state == .desktopVisible && rec.outputs.last?.rim == true)
        c.update { $0.screensAsleep = true }
        #expect(c.policy.state == .sleeping)
        c.update { $0.screensAsleep = false }

        c.setPlaying(false)                                           // duraklat: 30 sn (testte 120 ms) dolmadan görünür
        #expect(c.policy.state == .desktopVisible)
        try await waitFor { c.policy.state == .idle }
        #expect(c.policy.state == .idle && rec.outputs.last?.rim == false)
        c.setPlaying(true)
        #expect(c.policy.state == .desktopVisible)
    }

    /// `visibility.mode` saniyede bir okunur: yalnız Sahne Modu masaüstünü gizler.
    @Test func modeFromDefaults() async throws {
        let (c, rec, defaults) = make()
        c.start()
        defer { c.stop() }
        c.setPlaying(true)
        defaults.set("stageOnly", forKey: VisibilityCoordinator.modeKey)
        try await waitFor { c.policy.state == .desktopHidden }
        #expect(c.policy.state == .desktopHidden && rec.outputs.last?.lyrics == false)
        defaults.removeObject(forKey: VisibilityCoordinator.modeKey)
        try await waitFor { c.policy.state == .desktopVisible }
        #expect(c.policy.state == .desktopVisible)
    }

    /// M6-T6: ön plandaki Zoom/Keynote sunumu ve tam ekran masaüstünü gizler; panik her şeyi, tekrar basınca geri.
    @Test func autoHideAndPanic() {
        let (c, rec, defaults) = make()
        c.setPlaying(true)
        c.foregroundChanged(ForegroundAppChanged(bundleID: "us.zoom.xos", isFullscreen: false))
        #expect(c.policy.state == .desktopHidden && c.autoHideReason == "videoCall" && rec.outputs.last?.lyrics == false)
        c.foregroundChanged(ForegroundAppChanged(bundleID: "com.apple.iWork.Keynote", isFullscreen: false))
        #expect(c.policy.state == .desktopVisible && c.autoHideReason == nil)
        c.foregroundChanged(ForegroundAppChanged(bundleID: "com.apple.iWork.Keynote", isFullscreen: true))
        #expect(c.autoHideReason == "presentation")
        defaults.set(false, forKey: AutoHideRules.presentationKey)
        defaults.set(false, forKey: AutoHideRules.fullscreenKey)
        c.foregroundChanged(ForegroundAppChanged(bundleID: "com.apple.iWork.Keynote", isFullscreen: true))
        #expect(c.policy.state == .desktopVisible)

        var panics = 0
        c.onPanic = { panics += 1 }
        c.update { $0.stageActive = true }
        #expect(c.policy.state == .stage && rec.outputs.last?.card == true)
        c.togglePanic()
        #expect(c.policy.state == .desktopHidden && rec.outputs.last == VisibilityOutput.none && panics == 1)
        c.update { $0.stageActive = false }
        c.togglePanic()
        #expect(c.policy.state == .desktopVisible && rec.outputs.last?.rim == true)
    }

    /// Hedefler izin kapalıyken çalsa da gizli; izin gelince çalma durumuna göre görünür (ışık ve sözler).
    @Test func controllersRespectPolicy() {
        let overlay = OverlayController(eventBus: EventBus(), idleDelay: .seconds(30), defaults: freshDefaults())
        defer { overlay.stop() }
        overlay.allowed = false
        overlay.playbackChanged(.playing)
        #expect(!overlay.rim.isVisible && overlay.wantsVisible)
        overlay.allowed = true
        #expect(overlay.rim.isVisible)
        overlay.allowed = false
        #expect(!overlay.rim.isVisible)

        let lyrics = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, defaults: freshDefaults(), reduceMotion: { false })
        defer { lyrics.stop() }
        lyrics.allowed = false
        lyrics.trackChanged("A")
        lyrics.playbackChanged(.playing, trackID: "A")
        lyrics.lyricsReady(LyricsOverlayControllerTests.document("A"))
        #expect(!lyrics.windows.isVisible && lyrics.wantsVisible)
        lyrics.allowed = true
        #expect(lyrics.windows.isVisible)
    }

    /// Koşul gerçekleşene kadar bekler (en çok 5 sn): sabit uykular yük altında yetmiyordu.
    func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }
}
