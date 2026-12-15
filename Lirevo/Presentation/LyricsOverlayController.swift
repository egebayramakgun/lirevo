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
///   `ship`) ve `lyrics.preferEmoji` `defaults write` ile değişir, görünürken 1 sn içinde uygulanır.
/// - Sözler gelince kelime simgeleri `SymbolMapper` ile asenkron bulunur (M5-T12); sonuç parça değiştiyse atılır.
/// - Söz yoksa menü satırı (`menu`, M5-T15): bulunamadı → dosya ekle; yalnız senkronsuz → kullanıcı isterse yavaş
///   kayan belge (tercih bu oturumda parça başına hatırlanır).
@MainActor
final class LyricsOverlayController {
    static let styleKey = "lyrics.style"
    /// Şemadaki `icons.preferEmoji` (docs/backend_schema.md §4); varsayılan kapalı.
    static let preferEmojiKey = "lyrics.preferEmoji"
    /// Sahnedeki `icons.enabled` (M7-T3).
    static let iconsKey = "lyrics.icons"
    private var iconsEnabled = true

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
    /// Önizle (M7-T3): söz varsa çalmasa da göster.
    var forced = false {
        didSet { if forced != oldValue { setWindowsVisible(wantsVisible) } }
    }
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
    private var screenObserver: NSObjectProtocol?
    private let logger = Log.logger(.presentation)
    private let symbols: SymbolMapper?
    private var iconTask: Task<Void, Never>?
    /// Son parçanın eşleşmeleri (emoji tercihi değişince simgeler yeniden kurulur).
    private var lastMatches: (trackID: String, matches: [[SymbolMatch?]])?
    private var preferEmoji = false
    /// Kontrastı Artır (M7-T7, docs/ui_ux_brief.md §9): scrim %60, ikincil metin söz rengine yaklaşır.
    private let increaseContrast: @MainActor () -> Bool
    private var lastPalette: ResolvedPalette?
    static let scrimOpacity = 0.35
    static let contrastScrimOpacity = 0.6

    init(eventBus: EventBus, position: @escaping @MainActor () -> TimeInterval, idleDelay: Duration = .seconds(30),
         defaults: UserDefaults = .standard, symbols: SymbolMapper? = nil,
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         increaseContrast: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }) {
        self.eventBus = eventBus
        self.defaults = defaults
        self.symbols = symbols
        self.increaseContrast = increaseContrast
        preferEmoji = defaults.bool(forKey: Self.preferEmojiKey)
        iconsEnabled = (defaults.object(forKey: Self.iconsKey) as? Bool) ?? true
        self.idleDelay = idleDelay
        self.reduceMotion = reduceMotion
        model.position = position
        model.style = LyricsStyle(setting: defaults.string(forKey: Self.styleKey)) ?? .visual
        model.appearance.reduceMotion = reduceMotion()
        var makeScreen: (@MainActor (ScreenDescriptor) -> [OverlayWindowManager.Piece])?
        windows = OverlayWindowManager(layer: .content) { screen in makeScreen?(screen) ?? [] }
        makeScreen = { [weak self] screen in self?.makePieces(for: screen) ?? [] }
        applyContrast()
    }

    /// Yalnız ana ekran (menü çubuğunun olduğu, genel koordinatlarda başlangıcı 0,0). Ortada, ekranın %70'i genişlikte.
    /// Ekran yapılandırması değişti: yöneticinin kendi yeniden kurulumundan sonra tüm söz pencereleri yeniden kurulur.
    func screensChanged() {
        guard !windows.allPanels.isEmpty || windows.isVisible else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.windows.allPanels.isEmpty || self.windows.isVisible else { return }
            self.windows.reloadContent()
        }
    }

    /// Söz konumu (`lyrics.position`, M7-T3): orta, alt, sol alt, sağ alt.
    enum Position: String { case center, bottom, bottomLeft, bottomRight }
    private(set) var position = Position.center
    /// Sözlerin gösterileceği ekranın UUID'si (Ekranlar sekmesi, `lyrics.screen`); yoksa ya da bağlı değilse ana ekran.
    private var lyricsScreen: String?

    /// Pencere çerçevesi ve satır genişliği (ekrana göre, AppKit koordinatı y yukarı).
    static func layout(screen: CGSize, position: Position, font: CGFloat, contentHeight: CGFloat) -> (frame: CGRect, maxWidth: CGFloat) {
        let corner = position == .bottomLeft || position == .bottomRight
        let maxWidth = screen.width * (corner ? 0.4 : 0.7)
        let width = min(screen.width, maxWidth + font * 4)
        let height = min(screen.height, contentHeight + font * 2)
        let bottom = screen.height * 0.06
        let frame: CGRect = switch position {
        case .center: CGRect(x: (screen.width - width) / 2, y: (screen.height - height) / 2, width: width, height: height)
        case .bottom: CGRect(x: (screen.width - width) / 2, y: bottom, width: width, height: height)
        case .bottomLeft: CGRect(x: screen.width * 0.03, y: bottom, width: width, height: height)
        case .bottomRight: CGRect(x: screen.width * 0.97 - width, y: bottom, width: width, height: height)
        }
        return (frame, maxWidth)
    }

    private func makePieces(for screen: ScreenDescriptor) -> [OverlayWindowManager.Piece] {
        if let wanted = lyricsScreen, DisplaySettings.isConnected(wanted) {
            guard DisplaySettings.uuid(of: screen.id) == wanted else { return [] }
        } else {
            guard screen.frame.origin == .zero else { return [] }
        }
        let size = screen.frame.size
        let font = model.appearance.fontSize
        let layout = Self.layout(screen: size, position: position, font: font, contentHeight: model.appearance.contentHeight(for: model.style))
        model.appearance.maxWidth = layout.maxWidth
        let frame = layout.frame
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
        // Ekran eklendi/çıkarıldı: sözlerin ekranı değişmiş olabilir (seçili ekran çıkınca ana ekrana, geri gelince
        // ona). Pencere yöneticisi yalnız değişen ekranları yeniden kurar, değişmeyen ana ekranda söz hiç kurulmamış
        // olabilir; bu yüzden söz pencereleri tümden yeniden kurulur (M7-T3 elle test bulgusu).
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.appearance.reduceMotion = self.reduceMotion()
                self.applyContrast()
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
        let iconsOn = (defaults.object(forKey: Self.iconsKey) as? Bool) ?? true
        if emoji != preferEmoji || iconsOn != iconsEnabled {
            preferEmoji = emoji
            iconsEnabled = iconsOn
            // Kelime simgeleri kapalıysa simge seti boş (M7-T3 ayarı; önceden söz katmanına iletilmiyordu).
            model.icons = iconsOn ? lastMatches.map { LyricsIconSet.make(trackID: $0.trackID, matches: $0.matches, preferEmoji: emoji) } : nil
        }
        // Yazı tipi, ağırlık, boyut ve konum (M7-T3): değişince pencereler yeniden kurulur.
        var appearance = model.appearance
        appearance.fontFamily = defaults.string(forKey: "lyrics.font").flatMap(LyricsFontFamily.init(rawValue:)) ?? .sfProRounded
        appearance.fontWeight = defaults.string(forKey: "lyrics.weight").flatMap(LyricsFontWeight.init(rawValue:)) ?? .semibold
        appearance.fontSize = LyricsAppearance.fontSize(forSize: defaults.string(forKey: "lyrics.size") ?? "L")
        let position = defaults.string(forKey: "lyrics.position").flatMap(Position.init(rawValue:)) ?? .center
        let style = LyricsStyle(setting: defaults.string(forKey: Self.styleKey)) ?? .visual
        let layoutChanged = appearance.fontSize != model.appearance.fontSize || position != self.position || style != model.style
        if appearance != model.appearance { model.appearance = appearance }
        self.position = position
        if style != model.style {
            logger.notice("Söz stili: \(style.rawValue, privacy: .public)")
            model.style = style
        }
        let screen = defaults.string(forKey: DisplaySettings.lyricsScreenKey)
        let screenChanged = screen != lyricsScreen
        lyricsScreen = screen
        if layoutChanged || screenChanged, !windows.allPanels.isEmpty { windows.reloadContent() }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        prefsTask?.cancel()
        prefsTask = nil
        iconTask?.cancel()
        hideTask?.cancel()
        if let reduceMotionObserver { NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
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
            self.model.icons = self.iconsEnabled ? icons : nil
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
        lastPalette = palette
        func rgb(_ c: OKLab) -> SIMD3<Double> {
            let s = c.clampedToSRGB().sRGB
            return SIMD3(min(max(s.x, 0), 1), min(max(s.y, 0), 1), min(max(s.z, 0), 1))
        }
        let lyric = rgb(palette.lyric), secondary = rgb(palette.secondary)
        // Kontrastı Artır: ikincil metin söz rengine yarı yarıya yaklaşır.
        let contrast = increaseContrast()
        model.colors = LyricsColors(lyric: lyric, highlight: rgb(palette.highlight),
                                    secondary: contrast ? (secondary + lyric) / 2 : secondary)
    }

    /// Kontrastı Artır değişti: scrim ve renkler yeniden uygulanır.
    func applyContrast() {
        let contrast = increaseContrast()
        model.appearance.scrimOpacity = contrast ? Self.contrastScrimOpacity : Self.scrimOpacity
        if let lastPalette {
            apply(lastPalette)
        } else {
            let base = LyricsColors.fallback
            model.colors = LyricsColors(lyric: base.lyric, highlight: base.highlight,
                                        secondary: contrast ? (base.secondary + base.lyric) / 2 : base.secondary)
        }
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
        let visible = (wanted || forced && model.hasContent) && allowed && enabled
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
