// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import NowPlaying
import Persistence
import Testing
@testable import Lirevo

/// M8-T2: hata enjeksiyonu — uygulama ortamı her alt sistem bozukken kurulur, çökmez ve Sistem Durumu beklenen düşük
/// modu gösterir (docs/app_flow.md §13). Gerçek oynatıcılara ve sistem sesine dokunulmaz (sahte kaynaklar).
@MainActor
struct FaultInjectionTests {
    func environment(_ faults: Set<Fault>) -> (AppEnvironment, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "LirevoFaults-\(UUID().uuidString)")
        let storage = StorageLocations(appName: "Test", applicationSupportRoot: root, cachesRoot: root)
        let env = FaultInjection.$override.withValue(faults) {
            AppEnvironment(storage: storage, includeSampleServices: false,
                           nowPlayingSources: [MockSource(player: .spotify, timeline: MockTimeline([])),
                                               MockSource(player: .music, timeline: MockTimeline([]))],
                           audioSource: SilentCaptureSource(), defaults: SystemStatusTests.isolatedDefaults())
        }
        return (env, root)
    }

    func state(_ env: AppEnvironment, _ id: SubsystemID) -> HealthState? {
        env.systemStatus.entries.first { $0.id == id }?.state
    }

    func waitRegistered(_ env: AppEnvironment) async {
        let deadline = Date().addingTimeInterval(5)
        while !env.systemStatus.entries.contains(where: { $0.id == .persistence }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func tearDown(_ env: AppEnvironment, _ root: URL) async {
        await env.nowPlaying.stop()
        await env.database.stopMaintenanceSchedule()
        try? FileManager.default.removeItem(at: root)
    }

    /// Veritabanı açılamaz: bellek içi yedek, `persistence` kısıtlı; diğer her şey çalışır.
    @Test func badDatabase() async {
        let (env, root) = environment([.badDatabase])
        await waitRegistered(env)
        #expect(!env.database.isPersistent)
        if case .degraded = state(env, .persistence) {} else { Issue.record("persistence: \(String(describing: state(env, .persistence)))") }
        #expect(state(env, .rimLight) == .ok)
        await tearDown(env, root)
    }

    /// Metal yok: ışık `unavailable`, uygulama sürer.
    @Test func noMetal() async {
        let (env, root) = environment([.noMetal])
        await waitRegistered(env)
        #expect(state(env, .rimLight)?.needsAttention == true)
        #expect(env.database.isPersistent)
        await tearDown(env, root)
    }

    /// Hepsi birden: ortam kurulur, servisler kaydolur, menü uyarı gösterir; çökme yok.
    @Test func everythingBroken() async {
        let (env, root) = environment(Set(Fault.allCases))
        await waitRegistered(env)
        #expect(env.systemStatus.entries.count >= 9)
        #expect(env.systemStatus.needsAttention)
        #expect(!env.database.isPersistent && state(env, .rimLight)?.needsAttention == true)
        // Sahne, ayarlar ve menü durumları yine kurulu.
        #expect(env.settings != nil && env.menuScenes != nil && env.stage != nil)
        await tearDown(env, root)
    }
}
