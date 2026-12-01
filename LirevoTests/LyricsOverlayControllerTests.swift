// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Lyrics
import NowPlaying
import Palette
import Presentation
import Rendering
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct LyricsOverlayControllerTests {
    static func document(_ trackID: String) -> LyricsDocument {
        LyricsDocument(trackID: trackID, provider: .lrclib, language: "en", isInstrumental: false, lines: [
            LyricLine(index: 0, start: 1, end: 3, text: "hello world", words: [
                LyricWord(text: "hello", start: 1, end: 2, quality: .estimated),
                LyricWord(text: "world", start: 2, end: 3, quality: .estimated),
            ]),
        ], quality: .estimated)
    }

    func controller(idle: Duration = .milliseconds(150)) -> LyricsOverlayController {
        LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, idleDelay: idle, reduceMotion: { false })
    }

    @Test func showsOnlyWhilePlayingWithLyricsForCurrentTrack() {
        let c = controller()
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        #expect(!c.windows.isVisible)                                 // söz henüz yok
        c.lyricsReady(Self.document("B"))                             // başka parçanın sözü: yok sayılır
        #expect(!c.model.hasContent && !c.windows.isVisible)
        c.lyricsReady(Self.document("A"))
        #expect(c.model.hasContent && c.windows.isVisible && c.model.isPlaying)
        // Yalnız ana ekranda tek pencere, ekranın ortasında.
        #expect(c.windows.allPanels.count == 1)
        if let panel = c.windows.allPanels.first, let main = NSScreen.screens.first {
            #expect(abs(panel.frame.midX - main.frame.midX) < 1 && abs(panel.frame.midY - main.frame.midY) < 1)
            #expect(panel.ignoresMouseEvents && panel.sharingType == .none)
        }
    }

    @Test func trackChangeClearsAndUnavailableHides() {
        let c = controller()
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(Self.document("A"))
        c.trackChanged("B")
        #expect(!c.model.hasContent && !c.windows.isVisible)
        c.lyricsReady(Self.document("B"))
        #expect(c.windows.isVisible)
        c.lyricsUnavailable("B")
        #expect(!c.windows.isVisible)
    }

    @Test func pauseFreezesThenHidesAfterIdleDelay() async throws {
        let c = controller()
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(Self.document("A"))
        c.playbackChanged(.paused, trackID: "A")
        #expect(c.windows.isVisible && !c.model.isPlaying)            // hemen gizlenmez, zaman donar
        try await Task.sleep(for: .milliseconds(400))
        #expect(!c.windows.isVisible)
        c.playbackChanged(.playing, trackID: "A")
        #expect(c.windows.isVisible)
    }

    @Test func paletteSleepAndBudget() {
        let c = controller()
        defer { c.stop() }
        c.apply(ResolvedPalette(lyric: OKLab(hex: "#FFFFFF")!, highlight: OKLab(hex: "#FF0000")!, secondary: OKLab(hex: "#808080")!,
                                rimPrimary: OKLab(hex: "#FF0000")!, rimSecondary: OKLab(hex: "#0000FF")!))
        #expect(c.model.colors.highlight.x > 0.99 && c.model.colors.highlight.y < 0.01)
        #expect(abs(c.model.colors.secondary.x - 0.502) < 0.01)
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(Self.document("A"))
        c.setScreensAsleep(true)
        #expect(!c.model.isPlaying)
        c.setScreensAsleep(false)
        #expect(c.model.isPlaying)
    }

    @Test func statusDetailTexts() {
        #expect(AppEnvironment.lyricsDetail(LyricsStatus(trackID: nil, kind: .idle)) == nil)
        #expect(AppEnvironment.lyricsDetail(LyricsStatus(trackID: "x", kind: .searching)) != nil)
        #expect(AppEnvironment.lyricsDetail(LyricsStatus(trackID: "x", kind: .found(provider: .local, quality: .exact))) != nil)
    }
}
