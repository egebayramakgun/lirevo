// SPDX-License-Identifier: GPL-3.0-or-later

import Core

/// Sahte servis: Sistem Durumu iskeletini (M1-T5) gerçek servisler gelmeden göstermek için.
/// Yalnız Debug derlemesinde kaydedilir ve panelde "örnek veri" diye işaretlenir.
actor SampleHealthService: HealthReporting {
    nonisolated let id: SubsystemID
    private(set) var health: HealthState
    private let eventBus: EventBus?

    init(id: SubsystemID, health: HealthState, eventBus: EventBus? = nil) {
        self.id = id
        self.health = health
        self.eventBus = eventBus
    }

    func set(_ state: HealthState) {
        guard state != health else { return }
        health = state
        eventBus?.publish(HealthChanged(subsystem: id, state: state))
    }
}

enum SampleHealthServices {
    /// docs/app_flow.md §11 tablosundaki alt sistemler, çeşitli durumlarda.
    static func make(eventBus: EventBus?) -> [SampleHealthService] {
        [
            SampleHealthService(id: .spotify, health: .ok, eventBus: eventBus),
            SampleHealthService(id: .music, health: .unavailable(reason: "sample: app not running"), eventBus: eventBus),
            SampleHealthService(id: .systemAudio, health: .degraded(reason: "sample: synthetic pulse"), eventBus: eventBus),
            SampleHealthService(id: .lyrics, health: .ok, eventBus: eventBus),
            SampleHealthService(id: .lockScreen, health: .disabled, eventBus: eventBus),
            SampleHealthService(id: .power, health: .ok, eventBus: eventBus),
            SampleHealthService(id: .updates, health: .ok, eventBus: eventBus),
        ]
    }
}
