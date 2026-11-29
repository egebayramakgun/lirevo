// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import AppKit
import SwiftUI
import Core
import NowPlaying
import Observation
import Persistence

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
        defaults: UserDefaults = .standard
    ) {
        self.appInfo = appInfo
        eventBus = EventBus()
        healthRegistry = HealthRegistry()
        database = AppDatabase.open(at: storage.databaseURL, eventBus: eventBus)
        usesSampleServices = includeSampleServices
        systemStatus = SystemStatusModel(registry: healthRegistry, eventBus: eventBus)
        nowPlaying = NowPlayingServices(appInfo: appInfo, eventBus: eventBus, database: database, sources: nowPlayingSources)
        nowPlayingModel = NowPlayingModel(arbiter: nowPlaying.arbiter, clock: nowPlaying.clock, eventBus: eventBus)
        audioAnalysis = AudioAnalysisService(
            eventBus: eventBus, source: audioSource ?? AudioTapSession(),
            enabled: defaults.bool(forKey: Self.systemAudioEnabledKey))
        self.defaults = defaults
        analysisMonitor = AnalysisMonitor(eventBus: eventBus)
        overlay = OverlayController(eventBus: eventBus)

        let registry = healthRegistry
        let database = database
        let samples = includeSampleServices ? SampleHealthServices.make(eventBus: eventBus) : []
        let status = systemStatus
        let sources = nowPlaying.sources
        let palette = nowPlaying.palette
        let audio = audioAnalysis
        let rimHealth = overlay.health
        Task {
            // Sıra docs/app_flow.md §11 tablosunu izler; veritabanı en sonda.
            for source in sources { await registry.register(source) }
            await registry.register(audio)
            await registry.register(palette)
            await registry.register(rimHealth)
            for service in samples { await registry.register(service) }
            await registry.register(database)
            await database.startMaintenanceSchedule()
            await status.refresh()
        }
        systemStatus.startObserving()
        nowPlayingModel.start()
        overlay.start()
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
