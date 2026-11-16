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
    /// docs/app_flow.md §11 tablosundaki, henüz gerçek servisi olmayan alt sistemler, çeşitli durumlarda.
    /// Spotify ve Müzik gerçek kaynaklarla gelir (M2).
    static func make(eventBus: EventBus?) -> [SampleHealthService] {
        [
            SampleHealthService(id: .systemAudio, health: .degraded(reason: "sample: synthetic pulse"), eventBus: eventBus),
            SampleHealthService(id: .lyrics, health: .ok, eventBus: eventBus),
            SampleHealthService(id: .lockScreen, health: .disabled, eventBus: eventBus),
            SampleHealthService(id: .power, health: .ok, eventBus: eventBus),
            // Uyarı şeridinin Debug'da ve arayüz testinde deterministik görünmesi için.
            SampleHealthService(id: .updates, health: .unavailable(reason: "sample: offline"), eventBus: eventBus),
        ]
    }
}
