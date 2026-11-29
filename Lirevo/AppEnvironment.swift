// SPDX-License-Identifier: GPL-3.0-or-later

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

    /// Örnek (sahte) servisler kullanılıyor mu? Yalnız Debug derlemesinde, gerçek servisler gelene kadar.
    let usesSampleServices: Bool

    init(
        appInfo: AppInfo = .current,
        storage: StorageLocations = .current,
        includeSampleServices: Bool = AppEnvironment.sampleServicesDefault,
        nowPlayingSources: [any NowPlayingSource]? = nil
    ) {
        self.appInfo = appInfo
        eventBus = EventBus()
        healthRegistry = HealthRegistry()
        database = AppDatabase.open(at: storage.databaseURL, eventBus: eventBus)
        usesSampleServices = includeSampleServices
        systemStatus = SystemStatusModel(registry: healthRegistry, eventBus: eventBus)
        nowPlaying = NowPlayingServices(appInfo: appInfo, eventBus: eventBus, database: database, sources: nowPlayingSources)
        nowPlayingModel = NowPlayingModel(arbiter: nowPlaying.arbiter, clock: nowPlaying.clock, eventBus: eventBus)

        let registry = healthRegistry
        let database = database
        let samples = includeSampleServices ? SampleHealthServices.make(eventBus: eventBus) : []
        let status = systemStatus
        let sources = nowPlaying.sources
        let palette = nowPlaying.palette
        Task {
            // Sıra docs/app_flow.md §11 tablosunu izler; veritabanı en sonda.
            for source in sources { await registry.register(source) }
            await registry.register(palette)
            for service in samples { await registry.register(service) }
            await registry.register(database)
            await database.startMaintenanceSchedule()
            await status.refresh()
        }
        systemStatus.startObserving()
        nowPlayingModel.start()
        nowPlaying.start()
    }

    /// Sistem Durumu satırı için kullanıcı eylemi (varsa). Oynatıcı satırlarında Otomasyon izni:
    /// sorulmadıysa "İzin ver…" (sistem istemi), reddedildiyse "Ayarları Aç" (docs/app_flow.md §2, §11).
    func statusAction(for entry: HealthEntry) -> StatusRowAction? {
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
}
