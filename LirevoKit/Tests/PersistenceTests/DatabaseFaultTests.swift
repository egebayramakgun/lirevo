// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import Persistence

/// M8-T2: `badDatabase` hatası — kalıcı veritabanı açılamaz; bellek içi yedek, `persistence` `degraded`, sorunlu
/// dosyaya dokunulmaz (docs/app_flow.md §13).
struct DatabaseFaultTests {
    @Test func fallsBackToMemory() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "dbfault-\(UUID().uuidString)/lirevo.sqlite")
        let db = FaultInjection.$override.withValue([.badDatabase]) { AppDatabase.open(at: url) }
        #expect(!db.isPersistent)
        if case .degraded = await db.health {} else { Issue.record("degraded bekleniyordu: \(await db.health)") }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        // Bellek içinde çalışmayı sürdürür.
        try await db.storeLockScreenProbe(LockScreenProbeRecord(osBuild: "B", result: .ok))
        #expect(try await db.lockScreenProbe(osBuild: "B")?.result == .ok)
    }
}
