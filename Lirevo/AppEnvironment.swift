// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import AppKit
import SwiftUI
import Core
import Language
import LockScreenBridge
import Lyrics
import NowPlaying
import Observation
import os
import Palette
import Persistence
import Platform
import Presentation
import SceneEngine
import Services

/// Uygulama genelindeki servislerin sahibi (AppCoordinator'ın ilk hâli, docs/trd.md §3).
///
/// Her alt sistem bağımsız başarısız olabilir; burada hiçbir kurulum adımı uygulamayı düşürmez
/// (docs/app_flow.md §13).
@MainActor
final class AppEnvironment {
    let appInfo: AppInfo
    let eventBus: EventBus
    let healthRegistry: HealthRegistry
    let database: AppDatabase
    let systemStatus: SystemStatusModel
    let nowPlaying: NowPlayingServices
    let nowPlayingModel: NowPlayingModel
    let audioAnalysis: AudioAnalysisService
    let analysisMonitor: AnalysisMonitor
    let overlay: OverlayController
    let lyricsOverlay: LyricsOverlayController
    let power: PowerGovernor
    let screenSleep: ScreenSleepMonitor
    let lockState: LockStateMonitor
    /// Uzaktan kapatma dosyası (M8-T3) ve onun canlı bayrakları.
    let flags = LiveFlags()
    let capabilities: CapabilitiesService
    let remoteNotice: RemoteNotice
    let displayAwake: DisplayAwake
    private(set) var visibility: VisibilityCoordinator?
    let foregroundApps: ForegroundAppMonitor
    let hotkeys = Hotkeys()
    private(set) var shortcuts: ShortcutManager?
    private(set) var stage: StageController?
    private(set) var card: CardController?
    private(set) var menuScenes: MenuSceneState?
    private(set) var sceneApplier: SceneApplier?
    private(set) var settings: SettingsModel?
    private(set) var onboarding: OnboardingController?
    private(set) var sceneStore: SceneStore?
    /// Deneysel kilit ekranı katmanı (M9): etkinleştirme akışı ve Sistem Durumu satırı.
    private(set) var lockScreen: LockScreenActivation?
    let lockScreenHealth: LockScreenHealthService
    /// Kilitliyken pencereleri kilit ekranı alanına taşır (M9-T4).
    private(set) var lockHost: LockScreenHost?
    private var displayAwakeTasks: [Task<Void, Never>] = []
    /// Kelime → simge eşleyicisi (M5-T13); Fisheye Visual ve Visual simgeleri (M5-T12) kullanır.
    let symbols: SymbolMapper
    private var audioActivation: Task<Void, Never>?

    /// Kullanıcı sistem sesi analizine izin verdi mi ("İzin ver…" tıklandı). İzin istemi yalnız bundan sonra çıkar.
    static let systemAudioEnabledKey = "systemAudio.enabled"

    /// Örnek (sahte) servisler kullanılıyor mu? Yalnız Debug derlemesinde, gerçek servisler gelene kadar.
    let usesSampleServices: Bool

    init(
        appInfo: AppInfo = .current,
        storage: StorageLocations = .current,
        includeSampleServices: Bool = AppEnvironment.sampleServicesDefault,
        nowPlayingSources: [any NowPlayingSource]? = nil,
        audioSource: (any AudioCaptureSource)? = nil,
        /// Testlerde varsayılan `nil`: uzaktan kapatma dosyası için ağ isteği yapılmaz. Uygulama Info.plist'ten verir.
        capabilitiesConfiguration: CapabilitiesConfiguration? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.appInfo = appInfo
        eventBus = EventBus()
        healthRegistry = HealthRegistry()
        database = AppDatabase.open(at: storage.databaseURL, eventBus: eventBus)
        usesSampleServices = includeSampleServices
        systemStatus = SystemStatusModel(registry: healthRegistry, eventBus: eventBus)
        // Son geçerli kapatma dosyası burada uygulanır; özellikler bundan sonra kurulur.
        capabilities = CapabilitiesService(
            configuration: capabilitiesConfiguration, directory: storage.applicationSupport.appending(path: "capabilities"),
            flags: flags, appVersion: appInfo.version, defaults: defaults, eventBus: eventBus,
            fetch: CapabilitiesService.session(userAgent: appInfo.userAgent))
        remoteNotice = RemoteNotice(defaults: defaults)
        nowPlaying = NowPlayingServices(appInfo: appInfo, eventBus: eventBus, database: database, sources: nowPlayingSources, flags: flags)
        nowPlayingModel = NowPlayingModel(arbiter: nowPlaying.arbiter, clock: nowPlaying.clock, eventBus: eventBus)
        audioAnalysis = AudioAnalysisService(
            eventBus: eventBus, source: audioSource ?? AudioTapSession(),
            enabled: defaults.bool(forKey: Self.systemAudioEnabledKey))
        self.defaults = defaults
        analysisMonitor = AnalysisMonitor(eventBus: eventBus)
        let clock = nowPlaying.clock
        overlay = OverlayController(eventBus: eventBus, position: { clock.reading().lyricsPosition })
        power = PowerGovernor(eventBus: eventBus)
        screenSleep = ScreenSleepMonitor(eventBus: eventBus)
        lockState = LockStateMonitor(eventBus: eventBus)
        lockScreenHealth = LockScreenHealthService(eventBus: eventBus)
        foregroundApps = ForegroundAppMonitor(eventBus: eventBus)
        displayAwake = DisplayAwake(enabled: (defaults.object(forKey: DisplayAwake.enabledKey) as? Bool) ?? true)
        symbols = SymbolMapper(database: database, flags: flags,
                               userSeedURL: storage.applicationSupport.appending(path: "symbols/seed.json"))
        lyricsOverlay = LyricsOverlayController(eventBus: eventBus, position: { clock.reading().lyricsPosition },
                                                symbols: symbols)
        lyricsOverlay.menu.onShowUnsynced = { [weak lyricsOverlay] show in lyricsOverlay?.setShowUnsynced(show) }
        lyricsOverlay.menu.onAddFile = { [weak self] in self?.addLyricsFile() }

        #if DEBUG || LIREVO_BENCH
        // M5-T10 Fisheye CPU ölçümü: diğer servisler başlamaz (ölçüme karışmasın).
        if FisheyeBench.isRequested {
            Task { @MainActor in FisheyeBench.start() }
            return
        }
        #endif

        let registry = healthRegistry
        let database = database
        let samples = includeSampleServices ? SampleHealthServices.make(eventBus: eventBus) : []
        let status = systemStatus
        let sources = nowPlaying.sources
        let palette = nowPlaying.palette
        let symbols = symbols
        let lyrics = nowPlaying.lyrics
        let audio = audioAnalysis
        let rimHealth = overlay.health
        let power = power
        let lockScreenHealth = lockScreenHealth
        let capabilities = capabilities
        Task {
            // Sıra docs/app_flow.md §11 tablosunu izler; veritabanı en sonda.
            for source in sources { await registry.register(source) }
            await registry.register(audio)
            await registry.register(lyrics)
            await registry.register(palette)
            await registry.register(symbols)
            await registry.register(rimHealth)
            await registry.register(power)
            await registry.register(lockScreenHealth)
            await registry.register(capabilities)
            for service in samples { await registry.register(service) }
            await registry.register(database)
            await database.startMaintenanceSchedule()
            await status.refresh()
        }
        systemStatus.startObserving()
        let bridge = LockScreenBridge()
        let lockScreen = LockScreenActivation(bridge: bridge, probes: database, defaults: defaults,
                                              featureEnabled: { [flags] in flags[.lockScreenBridge] })
        lockScreen.onChange = { [weak lockScreen] _ in
            guard let health = lockScreen?.health else { return }
            Task { await lockScreenHealth.set(health) }
        }
        self.lockScreen = lockScreen
        Task { await lockScreen.refresh() }
        let lockHost = LockScreenHost(bridge: bridge, defaults: defaults, osBuild: lockScreen.osBuild)
        // "Yalnız Sahne Modu" görünürlüğünde kilit ekranına taşınmaz (VisibilityPolicy.showsOnLockScreen ile aynı).
        let lockPrefs = defaults
        lockHost.isEnabled = { [weak lockScreen] in
            lockScreen?.state == .enabled && VisibilityCoordinator.mode(in: lockPrefs) != .stageOnly
        }
        self.lockHost = lockHost
        startCapabilities(lockScreen: lockScreen)
        nowPlayingModel.start()
        overlay.start()
        lyricsOverlay.start()
        screenSleep.start()
        lockState.start()
        startDisplayAwake()
        let overlay = overlay, lyricsOverlay = lyricsOverlay
        let card = CardController(nowPlaying: nowPlayingModel, defaults: defaults)
        self.card = card
        let stage = StageController(lyrics: lyricsOverlay.model, nowPlaying: nowPlayingModel, card: card, defaults: defaults)
        self.stage = stage
        let visibility = VisibilityCoordinator(eventBus: eventBus, defaults: defaults, isLocked: lockState.isLocked) { [weak stage] output in
            overlay.allowed = output.rim
            // Sahne Modu'nda sözleri ve kartı sahne çizer; masaüstü katmanları gizli.
            let inStage = stage?.isActive ?? false
            lyricsOverlay.allowed = output.lyrics && !inStage
            card.allowed = output.card && !inStage
            overlay.forced = output.preview
            lyricsOverlay.forced = output.preview
        }
        // Ayarlar saniyede bir; menü ve sahne değişince hemen (M7-T2).
        let displayAwake = displayAwake, prefs = defaults
        let paletteService = nowPlaying.palette
        var lastColors: ColorSettings?
        let reloadAll: @MainActor () -> Void = {
            let colors = ColorSettings(defaults: prefs)
            if colors != lastColors {
                lastColors = colors
                let manual = colors.manualPalette, boost = colors.saturationBoost
                Task { await paletteService.setManual(manual); await paletteService.setSaturationBoost(boost) }
            }
            card.reloadSettings()
            overlay.reloadMotionPreferences()
            lyricsOverlay.reloadStyle()
            displayAwake.enabled = (prefs.object(forKey: DisplayAwake.enabledKey) as? Bool) ?? true
            // Performans seçimi (Verimli/Akıcı) değişmişse yeni kare hızı yayınlanır.
            Task { await power.refresh() }
        }
        visibility.onPrefsTick = reloadAll
        let sceneStore = SceneStore(folder: storage.applicationSupport.appending(path: "scenes", directoryHint: .isDirectory),
                                    defaults: defaults, eventBus: eventBus)
        self.sceneStore = sceneStore
        let applier = SceneApplier(store: sceneStore, defaults: defaults, eventBus: eventBus)
        applier.onApplied = { [weak self] in
            reloadAll()
            self?.menuScenes?.refresh()
            self?.settings?.refreshFromLive()
        }
        sceneApplier = applier
        let menuScenes = MenuSceneState(store: sceneStore, defaults: defaults)
        menuScenes.onChange = reloadAll
        menuScenes.openStage = { [weak stage] in stage?.open() }
        self.menuScenes = menuScenes
        let settings = SettingsModel(store: sceneStore, defaults: defaults)
        settings.onChange = { [weak menuScenes] in
            reloadAll()
            menuScenes?.refresh()
        }
        // Menü, kısayollar ve sahne değişimi ayar penceresine de yansısın.
        menuScenes.onChange = { [weak settings] in
            reloadAll()
            settings?.refreshFromLive()
        }
        settings.onPreview = { [weak visibility] in visibility?.preview() }
        // Dil değişimi (Ayarlar > Gelişmiş): yeni örnek o dille açılır.
        settings.onRestart = { IntentRelaunch.relaunch() }
        settings.loginItem = SystemLoginItem()
        self.settings = settings
        // İlk açılış (M7-T4): izin adımları atlanabilir; sahne ve görünürlük seçimi canlı uygulanır.
        let nowPlayingServices = nowPlaying, audioService = audioAnalysis
        let onboarding = OnboardingController { close in
            OnboardingModel(defaults: prefs, actions: .init(
                requestAutomation: { player in await nowPlayingServices.requestAccess(for: player) },
                openAutomationSettings: { nowPlayingServices.openAutomationSettings() },
                requestAudio: {
                    prefs.set(true, forKey: Self.systemAudioEnabledKey)
                    audioService.requestAccess()
                },
                selectScene: { id in Task { try? await sceneStore.setActive(id: id) } },
                setVisibility: { mode in prefs.set(mode.rawValue, forKey: VisibilityCoordinator.modeKey) },
                finished: close))
        }
        self.onboarding = onboarding
        settings.onShowOnboarding = { [weak onboarding] in onboarding?.show() }
        settings.lockScreen = lockScreen
        // Fiş/pil değişince Performans bölümü hemen güncellensin (M8-T1 elle test).
        let budgets = eventBus.subscribe(to: PowerBudget.self)
        Task { [weak settings] in
            for await budget in budgets { settings?.powerChanged(onBattery: budget.reason == .battery || PowerConditions.current().source == .battery) }
        }
        settings.onOpenStage = { [weak stage] in stage?.open() }
        if OnboardingModel.needsOnboarding(defaults) {
            Task { @MainActor [weak onboarding] in
                try? await Task.sleep(for: .milliseconds(600))
                onboarding?.show()
            }
        }
        applier.start()
        self.visibility = visibility
        stage.onActiveChange = { [weak visibility] active in visibility?.update { $0.stageActive = active } }
        visibility.onPanic = { [weak stage] in stage?.close() }
        visibility.start()
        wireLockScreen(visibility: visibility, card: card, stage: stage)
        let nowPlayingModel = nowPlayingModel
        stage.startIdleTrigger { nowPlayingModel.state == .playing }
        foregroundApps.start()
        // Genel kısayollar (M7-T5): ayarlanabilir, çakışma Kısayollar sekmesinde gösterilir.
        let shortcuts = ShortcutManager(hotkeys: hotkeys, defaults: defaults)
        self.shortcuts = shortcuts
        shortcuts.setHandler(.stageMode) { [weak stage] in stage?.toggle() }
        shortcuts.setHandler(.panicHide) { [weak visibility] in visibility?.togglePanic() }
        if let menuScenes = self.menuScenes {
            shortcuts.setHandler(.nextStyle) { [weak menuScenes] in menuScenes?.nextStyle() }
            shortcuts.setHandler(.toggleRim) { [weak menuScenes] in
                menuScenes?.refresh()
                if let m = menuScenes { m.setRim(!m.rimOn) }
            }
            shortcuts.setHandler(.nextScene) { [weak menuScenes] in menuScenes?.nextScene() }
        }
        let playing = nowPlayingModel
        shortcuts.setHandler(.syncBack) { playing.setUserOffset(playing.userOffset - 0.1) }
        shortcuts.setHandler(.syncForward) { playing.setUserOffset(playing.userOffset + 0.1) }
        shortcuts.registerAll()
        settings.shortcuts = shortcuts
        // App Intents (M7-T6): Kestirmeler, Siri ve Spotlight eylemleri bu ortama gider.
        IntentBridge.target = self
        IntentRelaunch.beforeRelaunch = { [weak self] in self?.hotkeys.unregisterAll() }
        // Kestirmeler'in arka plan açılışından devralınan Sahne Modu isteği (`IntentRelaunch`).
        if defaults.bool(forKey: IntentRelaunch.stageOnLaunchKey) {
            defaults.removeObject(forKey: IntentRelaunch.stageOnLaunchKey)
            Task { @MainActor [weak stage] in
                try? await Task.sleep(for: .milliseconds(800))
                stage?.open()
            }
        }
        // Işık güç bütçesine abone olduktan sonra: ilk bütçe hemen yayınlanır.
        Task { await power.start() }
        nowPlaying.start()
        // Ses analizi yalnız müzik çalarken (sunum hedefleri M4'te bu koşula eklenecek, docs/trd.md §4.4).
        let changes = eventBus.subscribe(to: PlaybackChanged.self)
        audioActivation = Task { [audio = audioAnalysis] in
            for await change in changes { audio.setActive(change.sample.state == .playing) }
        }
    }

    private let defaults: UserDefaults

    /// Sistem Ayarları > Gizlilik ve Güvenlik > Ekran ve Sistem Sesi Kaydı.
    static let audioCaptureSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// Sistem Durumu satırı için kullanıcı eylemi (varsa). Oynatıcı satırlarında Otomasyon izni:
    /// sorulmadıysa "İzin ver…" (sistem istemi), reddedildiyse "Ayarları Aç" (docs/app_flow.md §2, §11).
    /// Ekranı uyanık tutma (M6-T4, docs/app_flow.md §6): çalma, kilit, ekran uykusu ve hedeflerin görünürlüğü.
    private func startDisplayAwake() {
        let awake = displayAwake
        awake.setLocked(lockState.isLocked)
        let refreshTargets: @MainActor (Bool) -> Void = { [weak self] _ in
            guard let self else { return }
            awake.setTargetsVisible(self.overlay.rim.isVisible || self.lyricsOverlay.windows.isVisible)
        }
        overlay.onVisibilityChange = refreshTargets
        lyricsOverlay.onVisibilityChange = refreshTargets
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let locks = eventBus.subscribe(to: LockStateChanged.self)
        let sleeps = eventBus.subscribe(to: ScreenSleepChanged.self)
        displayAwakeTasks = [
            Task { for await e in playback { awake.setPlaying(e.sample.state == .playing) } },
            Task { for await e in locks { awake.setLocked(e.isLocked) } },
            Task { for await e in sleeps { awake.setScreensAsleep(e.isAsleep) } },
        ]
    }

    /// "Söz dosyası ekle" (M5-T15): dosya seçilir, yerel söz klasörüne parçanın adıyla kopyalanır, söz yeniden aranır.
    func addLyricsFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = LyricsFileImporter.allowedTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = String(localized: "Choose a lyrics file (.lrc or .ttml) for this song.")
        NSApp.activate()
        let arbiter = nowPlaying.arbiter, lyrics = nowPlaying.lyrics, menu = lyricsOverlay.menu, logger = Log.logger(.lyrics)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let track = await arbiter.state.track else { return }
                do {
                    let target = try LyricsFileImporter.importFile(url, artist: track.artist, title: track.title)
                    logger.notice("Söz dosyası eklendi: \(target.lastPathComponent, privacy: .private)")
                    menu.importFailed = false
                    menu.status = .importing
                    await lyrics.refresh(NowPlayingServices.query(track))
                } catch {
                    logger.error("Söz dosyası eklenemedi: \(String(describing: error), privacy: .public)")
                    menu.importFailed = true
                }
            }
        }
    }

    func statusAction(for entry: HealthEntry) -> StatusRowAction? {
        if entry.id == .systemAudio { return audioAction(for: entry.state) }
        guard let player = NowPlayingServices.player(for: entry.id), case let .unavailable(reason) = entry.state else { return nil }
        switch reason {
        case PolledPlayerSource.HealthReason.automationRequired:
            return StatusRowAction(kind: .allow) { [nowPlaying] in
                Task { await nowPlaying.requestAccess(for: player) }
            }
        case PolledPlayerSource.HealthReason.automationDenied:
            return StatusRowAction(kind: .openSettings) { [nowPlaying] in nowPlaying.openAutomationSettings() }
        default:
            return nil
        }
    }

    static var sampleServicesDefault: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Sistem Durumu satırının açıklama satırı (yalnız "Sistem sesi" için: ne yapıldığı ve tempo).
    func statusDetail(for entry: HealthEntry) -> Text? {
        if entry.id == .power { return Self.powerDetail(power.currentBudget) }
        if entry.id == .lyrics { return Self.lyricsDetail(nowPlaying.lyrics.status) }
        if entry.id == .symbols, entry.state.isOperational {
            return Self.symbolsDetail(wordCount: symbols.seedWordCount, usesEmbedding: symbols.usesEmbedding)
        }
        guard entry.id == .systemAudio, entry.state.isOperational else { return nil }
        switch analysisMonitor.mode {
        case .idle:
            return Text("Waiting for music")
        case .synthetic:
            return Text("Soft pulse (no audio)")
        case .analyzing:
            if let bpm = analysisMonitor.tempoBPM {
                return Text("Analyzing · \(Int(bpm.rounded())) BPM")
            }
            return Text("Analyzing")
        }
    }

    /// "Kelime simgeleri" satırı açıklaması: sözlük boyutu ve gömme genişletmesi.
    static func symbolsDetail(wordCount: Int, usesEmbedding: Bool) -> Text {
        usesEmbedding ? Text("\(wordCount) words · similar words included") : Text("\(wordCount) words")
    }

    /// "Söz kaynağı" satırı açıklaması: bu şarkı için kaynak ve zamanlama kalitesi (docs/app_flow.md §11).
    static func lyricsDetail(_ status: LyricsStatus) -> Text? {
        switch status.kind {
        case .idle: return nil
        case .searching: return Text("Searching…")
        case .instrumental: return Text("This song: instrumental")
        case let .found(provider, quality):
            let source: Text = provider == .local ? Text("local file") : Text(verbatim: "LRCLIB")
            return quality == .exact ? Text("This song: \(source) · word-timed") : Text("This song: \(source) · estimated timing")
        case .unavailable(.notFound): return Text("No lyrics found for this song")
        case .unavailable(.unsyncedOnly): return Text("Only unsynced lyrics for this song")
        case .unavailable(.unreachable): return Text("Lyrics service unreachable")
        }
    }

    /// "Güç" satırı açıklaması: kaynak ve ışığın kare hızı (docs/app_flow.md §11).
    static func powerDetail(_ budget: PowerBudget) -> Text {
        switch budget.reason {
        case .ac: Text("Plugged in · \(budget.maxFramesPerSecond) fps")
        case .battery: Text("On battery · \(budget.maxFramesPerSecond) fps")
        case .lowPower: Text("Low Power Mode · \(budget.maxFramesPerSecond) fps")
        case .thermal: Text("Mac is hot · light paused")
        }
    }

    /// "Sistem sesi" satırı: izin istenmediyse "İzin ver…" (tap kısa süre açılır, istem çıkar); çalarken sessizlik
    /// varsa "Ayarları Aç" (izin kapalı olabilir).
    private func audioAction(for state: HealthState) -> StatusRowAction? {
        switch state {
        case .unavailable(AudioAnalysisService.HealthReason.notRequested):
            return StatusRowAction(kind: .allow) { [audioAnalysis, defaults] in
                defaults.set(true, forKey: Self.systemAudioEnabledKey)
                audioAnalysis.requestAccess()
            }
        case .degraded(AudioAnalysisService.HealthReason.silent):
            return StatusRowAction(kind: .openSettings) { NSWorkspace.shared.open(Self.audioCaptureSettingsURL) }
        default:
            return nil
        }
    }
}

extension AppEnvironment {
    /// M9-T4: kilit ekranı katmanını görünürlük kuralına ve pencerelere bağlar.
    fileprivate func wireLockScreen(visibility: VisibilityCoordinator, card: CardController, stage: StageController) {
        guard let lockScreen, let lockHost else { return }
        let healthService = lockScreenHealth
        lockScreen.onChange = { [weak visibility, weak lockScreen] state in
            visibility?.update { $0.lockScreenAvailable = state == .enabled }
            guard let health = lockScreen?.health else { return }
            Task { await healthService.set(health) }
        }
        visibility.update { $0.lockScreenAvailable = lockScreen.state == .enabled }
        let overlay = overlay, lyricsOverlay = lyricsOverlay
        // Kilit ekranında yalnız ışık ve sözler (kart ve Sahne Modu taşınmaz; kullanıcı kararı 2026-12-19: kart kilitte
        // kısa bir git-gel yapıyordu, sahneden kilide geçiş sorunluydu).
        lockHost.windowNumbers = {
            overlay.rim.allPanels.map(\.windowNumber) + lyricsOverlay.windows.allPanels.map(\.windowNumber)
        }
        lockHost.onLockChange = { [weak stage] onLockScreen in if onLockScreen { stage?.close() } }
        lockHost.onFallback = { [weak visibility] in visibility?.update { $0.lockScreenAvailable = false } }
        lockHost.onUnlock = { [weak visibility, weak lockScreen] in
            // Kilit ekranı alanındaki pencereler bırakılır, masaüstünde yenileri kurulur.
            overlay.rim.reloadContent()
            lyricsOverlay.windows.reloadContent()
            visibility?.update { $0.lockScreenAvailable = lockScreen?.state == .enabled }
        }
        let locks = eventBus.subscribe(to: LockStateChanged.self)
        Task { [weak lockHost, weak lockScreen] in
            for await event in locks {
                lockHost?.lockChanged(event.isLocked)
                // Tek seferlik uyarı: alan bu kilitte açılamadıysa kilit açılınca menüde gösterilir.
                if !event.isLocked, lockHost?.takeFallbackNotice() == true { lockScreen?.fallbackNotice = true }
            }
        }
        if lockState.isLocked { lockHost.lockChanged(true) }
    }
}

extension AppEnvironment {
    /// Uzaktan kapatma dosyası: günlük kontrol; değişince kilit ekranı yeniden değerlendirilir, mesaj menüde gösterilir.
    fileprivate func startCapabilities(lockScreen: LockScreenActivation) {
        let updates = eventBus.subscribe(to: CapabilitiesUpdated.self)
        let service = capabilities, notice = remoteNotice
        Task { [weak lockScreen] in
            for await update in updates {
                notice.show(update.message)
                await lockScreen?.refresh()
            }
        }
        Task {
            notice.show(await service.state.message)
            await service.start()
        }
    }
}
