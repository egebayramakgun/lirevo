// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Observation

/// Sistem Durumu panelinin görünüm modeli. Kayıt defterinden okur, `HealthChanged` olaylarında yeniler.
@MainActor
@Observable
final class SystemStatusModel {
    private(set) var entries: [HealthEntry] = []
    /// Her yenilemede artar. Satır açıklamaları (ör. "Söz kaynağı: bu şarkı …") gözlenmeyen kaynaklardan okunur ve
    /// sağlık değişmeden değişebilir; `entries` eşit kalınca `@Observable` görünümü yenilemez, bu sayaç yeniler.
    private(set) var revision = 0

    var needsAttention: Bool { entries.needsAttention }

    @ObservationIgnored private let registry: HealthRegistry
    @ObservationIgnored private let eventBus: EventBus
    @ObservationIgnored private var observation: Task<Void, Never>?

    init(registry: HealthRegistry, eventBus: EventBus) {
        self.registry = registry
        self.eventBus = eventBus
    }

    func refresh() async {
        entries = await registry.snapshot()
        revision &+= 1
    }

    /// Bir alt sistemin sağlığı değiştikçe listeyi yeniler.
    func startObserving() {
        guard observation == nil else { return }
        let changes = eventBus.subscribe(to: HealthChanged.self)
        observation = Task { [weak self] in
            for await _ in changes {
                await self?.refresh()
            }
        }
    }

    func stopObserving() {
        observation?.cancel()
        observation = nil
    }
}
