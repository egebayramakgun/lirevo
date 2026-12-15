// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import AppKit
import Core
import Lyrics
import NowPlaying
import os
import Palette
import Platform
import Presentation
import Rendering
import SceneEngine

/// Masaüstü katmanının sahibi (M4). Şimdilik görünürlük: müzik çalarken görünür, duraklatma/durmadan
/// `idleDelay` (30 sn) sonra gizlenir (docs/app_flow.md §6 `Playing → Idle`). Tam `VisibilityPolicy` (kilit, mod,
/// gizleme kuralları) ilgili görevde gelir.
///
/// Işık: ekran başına `RimLightScreen` (dört şerit pencere, Metal). Renk paletten (`rimPrimary`, `rimSecondary`).
/// Metal kullanılamazsa ışık çizilmez, `rimLight` sağlığı `unavailable(metal)` olur; uygulama çalışmayı sürdürür.
///
/// Animasyon (M4-T4): `AnalysisFrame`'ler sahne motoruna (`SceneEngine`, M6-T1) gider; ekranlar her karede
/// `SceneFrame`'i sorar. Motor ayrıca paleti, kare hızını ve çalan parçanın sözlerini tutar (söze duyarlı ışık M6-T2).
/// Mod, sahne ayarları (M7) gelene kadar `rim.animation`, `rim.softFlash`, `rim.flashLimit`, `motion.beatWeight`
/// tercihlerinden okunur; görünürken saniyede bir yeniden okunur. Hareketi Azalt açıkken mod `idle` olur
/// (docs/ui_ux_brief.md §8).
@MainActor
final class OverlayController {
    let rim: OverlayWindowManager
    let health: RimLightHealth
    private(set) var screens: [CGDirectDisplayID: RimLightScreen] = [:]
    private(set) var params = RimParams()
    let scene: SceneEngine
    /// Işık görünürlüğü değişti (ekranı uyanık tutma, M6-T4).
    var onVisibilityChange: (@MainActor (Bool) -> Void)?
    /// Görünürlük kuralı ışığa izin veriyor mu (`VisibilityPolicy`, M6-T5). Kapalıyken çalsa da gizli.
    var allowed = true {
        didSet { if allowed != oldValue { setVisible(wantsVisible) } }
    }
    /// Çalma durumuna göre istenen görünürlük (izinden önce).
    private(set) var wantsVisible = false
    /// Önizle (M7-T3): çalmasa da göster.
    var forced = false {
        didSet { if forced != oldValue { setVisible(wantsVisible) } }
    }
    var motion: RimMotion { scene.motion }
    /// Güç bütçesi (M4-T7): kare hızı, parıltı kısıtı, termal sabit mod.
    private(set) var budget = PowerBudget.ac
    /// Ekranlar uyurken hiç çizim yapılmaz (M4-T7).
    private(set) var screensAsleep = false
    private let renderer: RimLightRenderer?
    private let eventBus: EventBus
    private let defaults: UserDefaults
    private let reduceMotion: @MainActor () -> Bool
    private var prefsTask: Task<Void, Never>?
    private var reduceMotionObserver: NSObjectProtocol?
    private let idleDelay: Duration
    private var tasks: [Task<Void, Never>] = []
    private var hideTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private let logger = Log.logger(.rendering)

    init(eventBus: EventBus, idleDelay: Duration = .seconds(30), renderer: RimLightRenderer? = try? RimLightRenderer(),
         defaults: UserDefaults = .standard, position: @escaping @MainActor () -> Double? = { nil },
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         increaseContrast: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }) {
        self.increaseContrast = increaseContrast
        scene = SceneEngine(position: position)
        self.eventBus = eventBus
        self.idleDelay = idleDelay
        self.renderer = renderer
        self.defaults = defaults
        self.reduceMotion = reduceMotion
        health = RimLightHealth(state: renderer == nil ? .unavailable(reason: "metal") : .ok)
        var makeScreen: (@MainActor (ScreenDescriptor) -> [OverlayWindowManager.Piece])?
        rim = OverlayWindowManager(layer: .rim) { screen in makeScreen?(screen) ?? [] }
        makeScreen = { [weak self] screen in self?.makePieces(for: screen) ?? [] }
        rim.onScreenRemoved = { [weak self] id in
            self?.screens.removeValue(forKey: id)?.invalidate()
        }
        motion.onContinuityChange = { [weak self] in
            guard let self else { return }
            for light in self.screens.values { light.motionChanged() }
        }
        reloadMotionPreferences()
    }

    /// Geçerli animasyon modu: Hareketi Azalt açıksa ya da termal kısıtlamada `idle`, değilse `rim.animation`
    /// (bilinmeyen değer → `musicSync`).
    var preferredMode: RimAnimationMode {
        if reduceMotion() || budget.staticRim { return .idle }
        return defaults.string(forKey: "rim.animation").flatMap(RimAnimationMode.init(rawValue:)) ?? .musicSync
    }

    /// Kontrastı Artır (M7-T7): ışığın parıltısı yarıya iner (docs/ui_ux_brief.md §9).
    private let increaseContrast: @MainActor () -> Bool

    /// Işık açık mı (`rim.enabled`, menüdeki hızlı geçiş; M7-T2).
    private(set) var enabled = true

    /// Sahne/menü ayarlarından ışık geometrisi ve görünümü (M7-T2): `rim.thickness` (pt), `rim.glow` (0–100),
    /// `rim.intensity` (0–100), `rim.stops`, `rim.ratio`. Geometri değişince şerit pencereleri yeniden kurulur.
    func reloadAppearancePreferences() {
        func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            (defaults.object(forKey: key) as? NSNumber).map { min(max($0.doubleValue, range.lowerBound), range.upperBound) } ?? fallback
        }
        var new = params
        new.thickness = number("rim.thickness", 12, 1...120)
        new.glow = number("rim.glow", 55, 0...100) * (increaseContrast() ? 0.5 : 1)
        new.intensity = number("rim.intensity", 80, 0...100) / 100
        new.stops = number("rim.stops", 2, 1...2)
        new.ratio = number("rim.ratio", 0.6, 0...1)
        if new != params {
            let geometryChanged = new.peakReach != params.peakReach
            params = new
            for light in screens.values { light.params = params }
            if geometryChanged, !rim.allPanels.isEmpty { rim.reloadContent() }
        }
        let displays = DisplaySettings(defaults: defaults)
        if displays != self.displays {
            self.displays = displays
            if !rim.allPanels.isEmpty || rim.isVisible { rim.reloadContent() }
        }
        let enabled = (defaults.object(forKey: "rim.enabled") as? Bool) ?? true
        if enabled != self.enabled {
            self.enabled = enabled
            logger.notice("Işık: \(enabled ? "açık" : "kapalı", privacy: .public)")
            setVisible(wantsVisible)
        }
    }

    func reloadMotionPreferences() {
        reloadAppearancePreferences()
        motion.softFlash = (defaults.object(forKey: "rim.softFlash") as? Bool) ?? true
        let flashLimit = (defaults.object(forKey: "rim.flashLimit") as? Bool) ?? true
        if flashLimit != motion.flashLimit {
            logger.notice("Flaş sınırlayıcı: \(flashLimit ? "açık" : "kapalı", privacy: .public)")
            motion.flashLimit = flashLimit
        }
        motion.beatWeight = (defaults.object(forKey: "motion.beatWeight") as? NSNumber).map { min(max($0.doubleValue, 0), 1) } ?? 0.7
        motion.wordWeight = (defaults.object(forKey: "motion.wordWeight") as? NSNumber).map { min(max($0.doubleValue, 0), 1) } ?? 0.4
        let mode = preferredMode
        if mode != motion.mode {
            logger.notice("Işık animasyonu: \(mode.rawValue, privacy: .public)")
            motion.mode = mode
        }
    }

    /// Yeni ya da değişen ekran (M4-T6): eski ışığın ekran saati durur, yenisi aynı `RimMotion`'ı kullandığı için
    /// akış ve nabız kaldığı yerden sürer.
    /// Ekran başına ışık (Ekranlar sekmesi, M7-T3).
    private(set) var displays = DisplaySettings()

    private func makePieces(for screen: ScreenDescriptor) -> [OverlayWindowManager.Piece] {
        guard let renderer else { return [] }
        let id = screen.id
        guard displays.rimEnabled(uuid: DisplaySettings.uuid(of: id)) else {
            screens.removeValue(forKey: id)?.invalidate()
            return []
        }
        screens.removeValue(forKey: id)?.invalidate()
        let light = RimLightScreen(screen: screen, renderer: renderer, params: params, scene: scene)
        light.maxFramesPerSecond = budget.maxFramesPerSecond
        screens[id] = light
        light.setActive(shouldDraw)
        return light.pieces.map { OverlayWindowManager.Piece(frame: $0.frame, view: $0.view) }
    }

    func start() {
        guard tasks.isEmpty else { return }
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let palettes = eventBus.subscribe(to: PaletteReady.self)
        let frames = eventBus.subscribe(to: AnalysisFrame.self)
        let budgets = eventBus.subscribe(to: PowerBudget.self)
        let sleeps = eventBus.subscribe(to: ScreenSleepChanged.self)
        let tracks = eventBus.subscribe(to: TrackChanged.self)
        let lyrics = eventBus.subscribe(to: LyricsReady.self)
        tasks = [
            Task { [weak self] in for await event in tracks { self?.trackChanged(event.track.id) } },
            Task { [weak self] in for await event in lyrics { self?.lyricsReady(event.document) } },
            Task { [weak self] in for await budget in budgets { self?.apply(budget) } },
            Task { [weak self] in for await event in sleeps { self?.setScreensAsleep(event.isAsleep) } },
            Task { [weak self] in for await change in playback { self?.playbackChanged(change.sample.state) } },
            Task { [weak self] in for await event in palettes { self?.apply(event.palette) } },
            Task { [weak self] in for await frame in frames { self?.scene.ingest(frame) } },
        ]
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadMotionPreferences() }
        }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        hideTask?.cancel()
        statsTask?.cancel()
        prefsTask?.cancel()
        if let reduceMotionObserver { NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver) }
        reduceMotionObserver = nil
        rim.tearDown()
    }

    func apply(_ budget: PowerBudget) {
        guard budget != self.budget else { return }
        self.budget = budget
        motion.limitGlow = budget.limitGlow
        scene.maxFramesPerSecond = budget.maxFramesPerSecond
        for light in screens.values { light.maxFramesPerSecond = budget.maxFramesPerSecond }
        reloadMotionPreferences()
    }

    /// Ekranlar uyurken ekran saatleri durur (0 çizim); uyanınca görünürse sürer.
    func setScreensAsleep(_ asleep: Bool) {
        guard asleep != screensAsleep else { return }
        screensAsleep = asleep
        for light in screens.values { light.setActive(shouldDraw) }
    }

    private var shouldDraw: Bool { rim.isVisible && !screensAsleep }

    /// Sahne motorundaki sözler yalnız çalan parçanınki (M6-T2 söze duyarlı ışık için).
    private var currentTrackID: String?

    func trackChanged(_ trackID: String) {
        currentTrackID = trackID
        if scene.timeline?.document.trackID != trackID { scene.timeline = nil }
    }

    func lyricsReady(_ document: LyricsDocument) {
        guard document.trackID == currentTrackID else { return }
        scene.timeline = LyricsTimeline(document: document)
    }

    func apply(_ palette: ResolvedPalette) {
        scene.palette = palette
        params.primary = Self.linear(palette.rimPrimary)
        params.secondary = Self.linear(palette.rimSecondary)
        motion.saturatedRed = FlashLimiter.isSaturatedRed(params.primary) || FlashLimiter.isSaturatedRed(params.secondary)
        for light in screens.values { light.params = params }
    }

    static func linear(_ color: OKLab) -> SIMD3<Float> {
        let c = color.clampedToSRGB().linearSRGB
        return SIMD3(Float(min(max(c.x, 0), 1)), Float(min(max(c.y, 0), 1)), Float(min(max(c.z, 0), 1)))
    }

    func playbackChanged(_ state: PlaybackState) {
        if state == .playing {
            hideTask?.cancel()
            hideTask = nil
            setVisible(true)
        } else if wantsVisible, hideTask == nil {
            let delay = idleDelay
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.setVisible(false)
                self?.hideTask = nil
            }
        }
    }

    private func setVisible(_ wanted: Bool) {
        wantsVisible = wanted
        let visible = (wanted || forced) && allowed && enabled
        rim.setVisible(visible)
        onVisibilityChange?(visible)
        for light in screens.values { light.setActive(shouldDraw) }
        statsTask?.cancel()
        statsTask = nil
        prefsTask?.cancel()
        prefsTask = nil
        guard visible else { return }
        reloadMotionPreferences()
        // Ayar arayüzü (M7) gelene kadar: `defaults write` ile yapılan değişiklikler görünürken 1 sn içinde uygulanır.
        prefsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.reloadMotionPreferences()
            }
        }
        guard let renderer else { return }
        // Görünürken 10 sn'de bir GPU süresi ve ekran başına kare hızı (teşhis; docs/manual_tests/M4.md).
        let initialCounts = screens.mapValues(\.frameCount)
        statsTask = Task { [weak self] in
            var lastCounts = initialCounts
            var lastTime = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                let now = ContinuousClock.now
                let elapsed = Double((now - lastTime).components.seconds) + Double((now - lastTime).components.attoseconds) / 1e18
                lastTime = now
                let counts = self.screens.mapValues(\.frameCount)
                let fps = counts.map { id, count in Double(count - (lastCounts[id] ?? count)) / max(elapsed, 0.001) }
                lastCounts = counts
                let fpsText = fps.map { String(format: "%.1f", $0) }.joined(separator: "/")
                let times = renderer.recentGPUTimes.sorted()
                guard !times.isEmpty else { continue }
                let median = times[times.count / 2] * 1000, p95 = times[Int(Double(times.count - 1) * 0.95)] * 1000
                self.logger.info("Işık GPU: medyan \(median, format: .fixed(precision: 3), privacy: .public) ms, p95 \(p95, format: .fixed(precision: 3), privacy: .public) ms, \(times.count, privacy: .public) kare; fps \(fpsText, privacy: .public) (bütçe \(self.budget.reason.rawValue, privacy: .public) \(self.budget.maxFramesPerSecond, privacy: .public))")
            }
        }
    }
}

/// `rimLight` alt sisteminin sağlığı (Sistem Durumu).
final class RimLightHealth: HealthReporting, @unchecked Sendable {
    let id = SubsystemID.rimLight
    private let state: OSAllocatedUnfairLock<HealthState>
    init(state: HealthState) { self.state = OSAllocatedUnfairLock(initialState: state) }
    var health: HealthState { state.withLock { $0 } }
}
