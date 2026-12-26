// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Language
import Lyrics
import NowPlaying
import Palette
import Presentation
import Rendering
import SwiftUI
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

    /// Kullanıcının gerçek `app.lirevo` ayarlarından bağımsız (test sunucusu uygulamanın kendisi).
    static func freshDefaults() -> UserDefaults {
        let name = "LyricsOverlayControllerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func controller(idle: Duration = .milliseconds(150), defaults: UserDefaults = freshDefaults()) -> LyricsOverlayController {
        LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, idleDelay: idle, defaults: defaults, reduceMotion: { false })
    }

    @Test func styleFromDefaultsResizesWindow() throws {
        let defaults = Self.freshDefaults()
        let c = controller(defaults: defaults)
        defer { c.stop() }
        #expect(c.model.style == .visual)                             // varsayılan
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(Self.document("A"))
        let visualHeight = try #require(c.windows.allPanels.first).frame.height

        defaults.set("fisheye", forKey: LyricsOverlayController.styleKey)
        c.reloadStyle()
        #expect(c.model.style == .fisheye)
        let panel = try #require(c.windows.allPanels.first)
        #expect(panel.frame.height > visualHeight && panel.isVisible)  // Fisheye daha uzun; yeniden kurulunca görünür kalır
        if let main = NSScreen.screens.first { #expect(abs(panel.frame.midY - main.frame.midY) < 1) }

        defaults.set("ship", forKey: LyricsOverlayController.styleKey)
        c.reloadStyle()
        #expect(c.model.style == .ship)
        defaults.set("fisheyeVisual", forKey: LyricsOverlayController.styleKey)
        c.reloadStyle()
        #expect(c.model.style == .fisheye)                              // eski Fisheye Visual → Fisheye
        defaults.set("bogus", forKey: LyricsOverlayController.styleKey)          // bilinmeyen → Visual
        c.reloadStyle()
        #expect(c.model.style == .visual)
    }

    static func metalView(in view: NSView?) -> LyricsMetalView? {
        guard let view else { return nil }
        if let metal = view as? LyricsMetalView { return metal }
        for sub in view.subviews { if let found = metalView(in: sub) { return found } }
        return nil
    }

    /// Fisheye ve Ship gerçek katman penceresinde Metal ile kare üretir; duraklatınca durur (M5-T10, M5-T11).
    @Test(arguments: ["fisheye", "ship"])
    func metalStyleDrawsWhilePlaying(style: String) async throws {
        let defaults = Self.freshDefaults()
        defaults.set(style, forKey: LyricsOverlayController.styleKey)
        let c = controller(idle: .seconds(30), defaults: defaults)
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(Self.document("A"))
        let panel = try #require(c.windows.allPanels.first)
        panel.contentView?.layoutSubtreeIfNeeded()
        await waitUntil { (Self.metalView(in: panel.contentView)?.frameCount ?? 0) > 5 }
        let view = try #require(Self.metalView(in: panel.contentView), "\(style): Metal görünümü yok")
        let playing = view.frameCount
        #expect(playing > 5, "çalarken kare üretilmedi (\(playing))")

        c.playbackChanged(.paused, trackID: "A")
        try await Task.sleep(for: .milliseconds(100))
        let paused = view.frameCount
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.frameCount - paused <= 1, "duraklatınca kare üretimi sürdü")
    }

    /// M5-T12: sözler gelince simgeler eşleyiciden asenkron gelir; parça değişince eski sonuç atılır; emoji tercihi
    /// değişince simgeler yeniden kurulur.
    @Test func iconsArriveAfterLyricsAndFollowTheTrack() async throws {
        let defaults = Self.freshDefaults()
        let mapper = SymbolMapper(database: nil, flags: LiveFlags(FeatureFlags(enabled: [])), symbolExists: { _ in true })
        let c = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, idleDelay: .seconds(30), defaults: defaults,
                                        symbols: mapper, reduceMotion: { false })
        defer { c.stop() }
        let doc = LyricsDocument(trackID: "A", provider: .lrclib, language: "en", isInstrumental: false, lines: [
            LyricLine(index: 0, start: 1, end: 3, text: "my heart in the rain", words: [
                LyricWord(text: "my", start: 1, end: 1.2, quality: .estimated),
                LyricWord(text: "heart", start: 1.2, end: 1.8, quality: .estimated),
                LyricWord(text: "in", start: 1.8, end: 2, quality: .estimated),
                LyricWord(text: "the", start: 2, end: 2.2, quality: .estimated),
                LyricWord(text: "rain", start: 2.2, end: 3, quality: .estimated),
            ]),
        ], quality: .estimated)
        c.trackChanged("A")
        c.lyricsReady(doc)
        await c.waitForIcons()
        let icons = try #require(c.model.icons)
        #expect(icons.trackID == "A" && icons.lines[0].map(\.wordIndex) == [1, 4] && icons.lines[0][0].symbol == "heart.fill")

        defaults.set(true, forKey: LyricsOverlayController.preferEmojiKey)
        c.reloadStyle()
        #expect(c.model.icons?.lines[0][0].symbol == nil && c.model.icons?.lines[0][0].emoji == "❤️")

        c.trackChanged("B")
        #expect(c.model.icons == nil)
        c.trackChanged("A")
        c.lyricsReady(doc)
        c.trackChanged("C")                                            // simge araması bitmeden parça değişti
        await c.waitForIcons()
        #expect(c.model.icons == nil)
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
        c.lyricsUnavailable(LyricsUnavailable(trackID: "B", reason: .notFound))
        #expect(!c.windows.isVisible)
    }

    /// M5-T15: söz gösterilemeyen durumlar menü satırına yansır; senkronsuz söz kullanıcı isterse yavaş kayan modda
    /// gösterilir, tercih parça başına (oturumda) hatırlanır.
    @Test func menuStatusAndUnsyncedMode() {
        let c = controller()
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsUnavailable(LyricsUnavailable(trackID: "A", reason: .notFound))
        #expect(c.menu.status == .notFound && !c.windows.isVisible)
        c.lyricsUnavailable(LyricsUnavailable(trackID: "A", reason: .unreachable))
        #expect(c.menu.status == .unreachable)
        c.lyricsUnavailable(LyricsUnavailable(trackID: "OTHER", reason: .notFound))
        #expect(c.menu.status == .unreachable)                          // başka parçanın olayı yok sayılır

        let plain = LyricsDocument(trackID: "A", provider: .lrclib, language: "en", isInstrumental: false, lines: [
            LyricLine(index: 0, start: 1, end: 5, text: "plain words", words: []),
        ], quality: .estimated)
        c.lyricsUnavailable(LyricsUnavailable(trackID: "A", reason: .unsyncedOnly, unsynced: plain))
        #expect(c.menu.status == .unsynced(showing: false) && !c.windows.isVisible)
        c.setShowUnsynced(true)
        #expect(c.menu.status == .unsynced(showing: true) && c.windows.isVisible)
        #expect(c.model.timeline?.lines.first?.words.isEmpty == true)
        c.setShowUnsynced(false)
        #expect(c.menu.status == .unsynced(showing: false) && !c.windows.isVisible)

        // Senkronsuz belge olmadan gelen unsyncedOnly: gösterilecek bir şey yok, "bulunamadı" gibi.
        c.lyricsUnavailable(LyricsUnavailable(trackID: "A", reason: .unsyncedOnly))
        #expect(c.menu.status == .notFound)

        // Tercih hatırlanır: parçaya dönünce kendiliğinden gösterilir.
        c.lyricsUnavailable(LyricsUnavailable(trackID: "A", reason: .unsyncedOnly, unsynced: plain))
        c.setShowUnsynced(true)
        c.trackChanged("B")
        #expect(c.menu.status == .none && !c.windows.isVisible)
        c.lyricsReady(Self.document("B"))
        #expect(c.menu.status == .none)
        c.trackChanged("A")
        c.lyricsUnavailable(LyricsUnavailable(trackID: "A", reason: .unsyncedOnly, unsynced: plain))
        #expect(c.menu.status == .unsynced(showing: true) && c.windows.isVisible)
    }

    /// "Dosya ekle": parçanın adıyla yerel söz klasörüne kopyalanır, aynı ad varsa değiştirilir; ad güvenli.
    @Test func lyricsFileImportNamesAndReplaces() throws {
        #expect(LyricsFileImporter.fileName(artist: "AC/DC", title: "Back: Again", extension: "LRC") == "AC-DC - Back- Again.lrc")
        #expect(LyricsFileImporter.fileName(artist: "..hidden", title: " ", extension: "ttml") == "hidden - Unknown.ttml")
        let tmp = FileManager.default.temporaryDirectory.appending(path: "lirevo-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let source = tmp.appending(path: "download.lrc")
        try "[00:01.00]first".write(to: source, atomically: true, encoding: .utf8)
        let folder = tmp.appending(path: "Lyrics")
        let target = try LyricsFileImporter.importFile(source, artist: "Artist", title: "Song", folder: folder)
        #expect(target.lastPathComponent == "Artist - Song.lrc")
        try "[00:02.00]second".write(to: source, atomically: true, encoding: .utf8)
        _ = try LyricsFileImporter.importFile(source, artist: "Artist", title: "Song", folder: folder)
        #expect(try String(contentsOf: target, encoding: .utf8) == "[00:02.00]second")
        #expect(FileManager.default.fileExists(atPath: source.path))       // kaynak yerinde kalır
    }

    @Test func pauseFreezesThenHidesAfterIdleDelay() async throws {
        let c = controller()
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(Self.document("A"))
        c.playbackChanged(.paused, trackID: "A")
        #expect(c.windows.isVisible && !c.model.isPlaying)            // hemen gizlenmez, zaman donar
        await waitUntil { !c.windows.isVisible }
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
