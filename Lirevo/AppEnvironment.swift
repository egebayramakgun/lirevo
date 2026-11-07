// SPDX-License-Identifier: GPL-3.0-or-later

import Core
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

    /// Örnek (sahte) servisler kullanılıyor mu? Yalnız Debug derlemesinde, gerçek servisler gelene kadar.
    let usesSampleServices: Bool

    init(
        appInfo: AppInfo = .current,
        storage: StorageLocations = .current,
        includeSampleServices: Bool = AppEnvironment.sampleServicesDefault
    ) {
        self.appInfo = appInfo
        eventBus = EventBus()
        healthRegistry = HealthRegistry()
        database = AppDatabase.open(at: storage.databaseURL, eventBus: eventBus)
        usesSampleServices = includeSampleServices
        systemStatus = SystemStatusModel(registry: healthRegistry, eventBus: eventBus)

        let registry = healthRegistry
        let database = database
        let samples = includeSampleServices ? SampleHealthServices.make(eventBus: eventBus) : []
        let status = systemStatus
        Task {
            // Sıra docs/app_flow.md §11 tablosunu izler; veritabanı en sonda.
            for service in samples { await registry.register(service) }
            await registry.register(database)
            await database.startMaintenanceSchedule()
            await status.refresh()
        }
        systemStatus.startObserving()
    }

    static var sampleServicesDefault: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
}
