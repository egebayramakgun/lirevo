// SPDX-License-Identifier: GPL-3.0-or-later

/// Bir alt sistemin anlık sağlık kaydı.
public struct HealthEntry: Sendable, Equatable, Identifiable {
    public let id: SubsystemID
    public let state: HealthState

    public init(id: SubsystemID, state: HealthState) {
        self.id = id
        self.state = state
    }
}

/// Sistem Durumu panelinin kaynağı: kayıtlı servisleri kayıt sırasıyla tutar ve sağlıklarını okur
/// (docs/app_flow.md §11, docs/trd.md §3.2).
///
/// Değişiklik bildirimi için servisler `HealthChanged` yayınlar; tüketici (UI) bu olayda
/// `snapshot()`'ı yeniden çağırır. Kayıt defteri kendi başına olay dinlemez, böylece tek doğruluk
/// kaynağı servislerin `health` değeri olarak kalır.
public actor HealthRegistry {
    private var reporters: [any HealthReporting] = []

    public init() {}

    /// Servisi kaydeder. Aynı kimlikle ikinci kayıt öncekinin yerini alır (sıra korunur).
    public func register(_ reporter: any HealthReporting) {
        if let index = reporters.firstIndex(where: { $0.id == reporter.id }) {
            reporters[index] = reporter
        } else {
            reporters.append(reporter)
        }
    }

    public func unregister(_ id: SubsystemID) {
        reporters.removeAll { $0.id == id }
    }

    public var registeredIDs: [SubsystemID] {
        reporters.map(\.id)
    }

    /// Tüm servislerin o anki durumu, kayıt sırasıyla.
    public func snapshot() async -> [HealthEntry] {
        var entries: [HealthEntry] = []
        entries.reserveCapacity(reporters.count)
        for reporter in reporters {
            entries.append(HealthEntry(id: reporter.id, state: await reporter.health))
        }
        return entries
    }
}

public extension Array where Element == HealthEntry {
    /// Menü ikonunda ve panelde uyarı gösterilmeli mi? (docs/app_flow.md §9, docs/ui_ux_brief.md §4)
    var needsAttention: Bool {
        contains { $0.state.needsAttention }
    }
}
