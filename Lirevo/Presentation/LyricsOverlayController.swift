// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Language
import Lyrics
import NowPlaying
import os
import Palette
import Platform
import Presentation
import Rendering
import SwiftUI

/// Masaüstü söz katmanı (M5-T9): ana ekranda, ortada, tıklanamaz pencere; Visual stil.
///
/// - Görünür: müzik çalıyor ve parçanın sözleri hazır. Duraklatınca zaman donar, 30 sn sonra gizlenir (ışıkla
///   aynı kural; tam `VisibilityPolicy` sonra).
/// - Parça değişince eski sözler hemen kalkar; yeni parçanın `LyricsReady`'si gelince görünür.
/// - Renkler paletten, kare hızı güç bütçesinden; ekranlar uyurken kare üretilmez.
/// - Konum ve stil ayarları (M7) gelene kadar: ortada, 44 pt; stil `lyrics.style` (`visual` varsayılan, `fisheye`,
///   `ship`, `fisheyeVisual`) ve `lyrics.preferEmoji` `defaults write` ile değişir, görünürken 1 sn içinde uygulanır.
/// - Sözler gelince kelime simgeleri `SymbolMapper` ile asenkron bulunur (M5-T12); sonuç parça değiştiyse atılır.
/// - Söz yoksa menü satırı (`menu`, M5-T15): bulunamadı → dosya ekle; yalnız senkronsuz → kullanıcı isterse yavaş
///   kayan belge (tercih bu oturumda parça başına hatırlanır).
@MainActor
final class LyricsOverlayController {
    static let styleKey = "lyrics.style"
    /// Şemadaki `icons.preferEmoji` (docs/backend_schema.md §4); varsayılan kapalı.
    static let preferEmojiKey = "lyrics.preferEmoji"

    let model = LyricsPresentationModel()
    let menu = LyricsMenuState()
    /// Söz katmanı görünürlüğü değişti (ekranı uyanık tutma, M6-T4).
    var onVisibilityChange: (@MainActor (Bool) -> Void)?
    /// Görünürlük kuralı sözlere izin veriyor mu (`VisibilityPolicy`, M6-T5).
    var allowed = true {
        didSet { if allowed != oldValue { setWindowsVisible(wantsVisible) } }
    }
    /// Çalma ve söz durumuna göre istenen görünürlük (izinden önce).
    private(set) var wantsVisible = false
    /// Yalnız senkronsuz sözü olan çalan parçanın yavaş kayan belgesi.
    private var unsyncedDocument: LyricsDocument?
    /// "Yine de göster" denmiş parçalar (oturum boyunca).
    private var showUnsyncedTracks: Set<String> = []
    let windows: OverlayWindowManager
    private(set) var currentTrackID: String?
    private(set) var isPlaying = false
    private var screensAsleep = false
    private let eventBus: EventBus
    private let defaults: UserDefaults
    private let idleDelay: Duration
    private let reduceMotion: @MainActor () -> Bool
    private var tasks: [Task<Void, Never>] = []
    private var hideTask: Task<Void, Never>?
    private var prefsTask: Task<Void, Never>?
    private var reduceMotionObserver: NSObjectProtocol?
    private let logger = Log.logger(.presentation)
    private let symbols: SymbolMapper?
    private var iconTask: Task<Void, Never>?
    /// Son parçanın eşleşmeleri (emoji tercihi değişince simgeler yeniden kurulur).
    private var lastMatches: (trackID: String, matches: [[SymbolMatch?]])?
    private var preferEmoji = false

    init(eventBus: EventBus, position: @escaping @MainActor () -> TimeInterval, idleDelay: Duration = .seconds(30),
         defaults: UserDefaults = .standard, symbols: SymbolMapper? = nil,
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.eventBus = eventBus
        self.defaults = defaults
        self.symbols = symbols
        preferEmoji = defaults.bool(forKey: Self.preferEmojiKey)
        self.idleDelay = idleDelay
        self.reduceMotion = reduceMotion
        model.position = position
        model.style = LyricsStyle(setting: defaults.string(forKey: Self.styleKey)) ?? .visual
        model.appearance.reduceMotion = reduceMotion()
        var makeScreen: (@MainActor (ScreenDescriptor) -> [OverlayWindowManager.Piece])?
        windows = OverlayWindowManager(layer: .content) { screen in makeScreen?(screen) ?? [] }
        makeScreen = { [weak self] screen in self?.makePieces(for: screen) ?? [] }
    }

    /// Yalnız ana ekran (menü çubuğunun olduğu, genel koordinatlarda başlangıcı 0,0). Ortada, ekranın %70'i genişlikte.
    private func makePieces(for screen: ScreenDescriptor) -> [OverlayWindowManager.Piece] {
        guard screen.frame.origin == .zero else { return [] }
        let size = screen.frame.size
        model.appearance.maxWidth = size.width * 0.7
        let font = model.appearance.fontSize
        let width = min(size.width, size.width * 0.7 + font * 4)
        let height = min(size.height, model.appearance.contentHeight(for: model.style) + font * 2)
        let frame = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
        let view = NSHostingView(rootView: LyricsOverlayView(model: model))
        view.sizingOptions = []
        view.setAccessibilityIdentifier("lyrics.overlay")
        return [OverlayWindowManager.Piece(frame: frame, view: view)]
    }

    func start() {
        guard tasks.isEmpty else { return }
        let tracks = eventBus.subscribe(to: TrackChanged.self)
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let ready = eventBus.subscribe(to: LyricsReady.self)
        let unavailable = eventBus.subscribe(to: LyricsUnavailable.self)
        let palettes = eventBus.subscribe(to: PaletteReady.self)
        let budgets = eventBus.subscribe(to: PowerBudget.self)
        let sleeps = eventBus.subscribe(to: ScreenSleepChanged.self)
        tasks = [
            Task { [weak self] in for await e in tracks { self?.trackChanged(e.track.id) } },
            Task { [weak self] in for await e in playback { self?.playbackChanged(e.sample.state, trackID: e.track?.id) } },
            Task { [weak self] in for await e in ready { self?.lyricsReady(e.document) } },
            Task { [weak self] in for await e in unavailable { self?.lyricsUnavailable(e) } },
            Task { [weak self] in for await e in palettes { self?.apply(e.palette) } },
            Task { [weak self] in for await e in budgets { self?.model.maxFramesPerSecond = e.maxFramesPerSecond } },
            Task { [weak self] in for await e in sleeps { self?.setScreensAsleep(e.isAsleep) } },
        ]
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.appearance.reduceMotion = self.reduceMotion()
            }
        }
    }

    /// `lyrics.style` değiştiyse uygular; pencere yüksekliği stile bağlı olduğu için pencereler yeniden kurulur.
    /// Sözler açık mı (`lyrics.enabled`, menüdeki hızlı geçiş; M7-T2).
    private(set) var enabled = true

    func reloadStyle() {
        let enabled = (defaults.object(forKey: "lyrics.enabled") as? Bool) ?? true
        if enabled != self.enabled {
            self.enabled = enabled
            logger.notice("Sözler: \(enabled ? "açık" : "kapalı", privacy: .public)")
            setWindowsVisible(wantsVisible)
        }
        let emoji = defaults.bool(forKey: Self.preferEmojiKey)
        if emoji != preferEmoji {
            preferEmoji = emoji
            if let lastMatches { model.icons = LyricsIconSet.make(trackID: lastMatches.trackID, matches: lastMatches.matches, preferEmoji: emoji) }
        }
        let style = LyricsStyle(setting: defaults.string(forKey: Self.styleKey)) ?? .visual
        guard style != model.style else { return }
        logger.notice("Söz stili: \(style.rawValue, privacy: .public)")
        model.style = style
        if !windows.allPanels.isEmpty { windows.reloadContent() }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        prefsTask?.cancel()
        prefsTask = nil
        iconTask?.cancel()
        hideTask?.cancel()
        if let reduceMotionObserver { NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver) }
        reduceMotionObserver = nil
        windows.tearDown()
    }

    func trackChanged(_ trackID: String) {
        guard trackID != currentTrackID else { return }
        currentTrackID = trackID
        iconTask?.cancel()
        model.icons = nil
        unsyncedDocument = nil
        menu.status = .none
        withAnimation(.easeOut(duration: 0.3)) { model.timeline = nil }
        updateVisibility()
    }

    func lyricsReady(_ document: LyricsDocument) {
        guard document.trackID == currentTrackID else { return }
        menu.status = .none
        unsyncedDocument = nil
        present(document)
    }

    private func present(_ document: LyricsDocument) {
        logger.notice("Sözler gösteriliyor: \(document.lines.count, privacy: .public) satır, \(document.quality.rawValue, privacy: .public)")
        withAnimation(.easeIn(duration: 0.3)) { model.timeline = LyricsTimeline(document: document) }
        updateVisibility()
        findIcons(for: document)
    }

    /// Kelime simgeleri (Visual ve Fisheye Visual): eşleyici asenkron; bittiğinde parça hâlâ aynıysa modele yazılır.
    private func findIcons(for document: LyricsDocument) {
        iconTask?.cancel()
        guard let symbols else { return }
        iconTask = Task { [weak self] in
            let matches = await symbols.matches(for: document)
            guard !Task.isCancelled, let self, self.currentTrackID == document.trackID else { return }
            self.lastMatches = (document.trackID, matches)
            let icons = LyricsIconSet.make(trackID: document.trackID, matches: matches, preferEmoji: self.preferEmoji)
            self.model.icons = icons
            let lines = icons.lines.filter { !$0.isEmpty }.count
            self.logger.notice("Söz simgeleri: \(lines, privacy: .public)/\(document.lines.count, privacy: .public) satır")
        }
    }

    /// Testler: süren simge aramasının bitmesini bekler.
    func waitForIcons() async { await iconTask?.value }

    func lyricsUnavailable(_ event: LyricsUnavailable) {
        guard event.trackID == currentTrackID else { return }
        model.timeline = nil
        unsyncedDocument = nil
        switch event.reason {
        case .notFound: menu.status = .notFound
        case .unreachable: menu.status = .unreachable
        case .unsyncedOnly:
            unsyncedDocument = event.unsynced
            menu.status = event.unsynced == nil ? .notFound : .unsynced(showing: false)
            if event.unsynced != nil, showUnsyncedTracks.contains(event.trackID) { setShowUnsynced(true) }
        }
        updateVisibility()
    }

    /// "Yine de göster" / "Gizle": senkronsuz sözleri yavaş kayan modda gösterir ya da kaldırır.
    func setShowUnsynced(_ show: Bool) {
        guard let trackID = currentTrackID, let document = unsyncedDocument else { return }
        if show { showUnsyncedTracks.insert(trackID) } else { showUnsyncedTracks.remove(trackID) }
        menu.status = .unsynced(showing: show)
        if show {
            logger.notice("Senkronsuz sözler gösteriliyor (yavaş kayan): \(document.lines.count, privacy: .public) satır")
            present(document)
        } else {
            iconTask?.cancel()
            model.icons = nil
            withAnimation(.easeOut(duration: 0.3)) { model.timeline = nil }
            updateVisibility()
        }
    }

    func playbackChanged(_ state: PlaybackState, trackID: String?) {
        if let trackID, trackID != currentTrackID { trackChanged(trackID) }
        isPlaying = state == .playing
        updateVisibility()
    }

    func apply(_ palette: ResolvedPalette) {
        func rgb(_ c: OKLab) -> SIMD3<Double> {
            let s = c.clampedToSRGB().sRGB
            return SIMD3(min(max(s.x, 0), 1), min(max(s.y, 0), 1), min(max(s.z, 0), 1))
        }
        model.colors = LyricsColors(lyric: rgb(palette.lyric), highlight: rgb(palette.highlight), secondary: rgb(palette.secondary))
    }

    func setScreensAsleep(_ asleep: Bool) {
        screensAsleep = asleep
        model.isPlaying = isPlaying && !asleep
    }

    /// Çalarken ve söz varken görünür; duraklatınca `idleDelay` sonra gizlenir.
    private func updateVisibility() {
        model.isPlaying = isPlaying && !screensAsleep
        if isPlaying, model.hasContent {
            hideTask?.cancel()
            hideTask = nil
            setWindowsVisible(true)
        } else if !model.hasContent {
            hideTask?.cancel()
            hideTask = nil
            setWindowsVisible(false)
        } else if wantsVisible, hideTask == nil {
            let delay = idleDelay
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.setWindowsVisible(false)
                self?.hideTask = nil
            }
        }
    }

    /// Görünürken stil ayarı saniyede bir okunur (ayar arayüzü M7'de; ışıktaki `rim.*` ile aynı yol).
    private func setWindowsVisible(_ wanted: Bool) {
        wantsVisible = wanted
        let visible = wanted && allowed && enabled
        if visible, prefsTask == nil {
            reloadStyle()
            prefsTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.reloadStyle()
                }
            }
        } else if !visible {
            prefsTask?.cancel()
            prefsTask = nil
        }
        windows.setVisible(visible)
        onVisibilityChange?(visible)
    }
}
