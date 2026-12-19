// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Persistence

/// M9-T2: `lockscreen_probe` — build başına sonuç yazma, üzerine yazma, okuma ve silme.
struct LockScreenProbeStoreTests {
    @Test func storeReadReplaceClear() async throws {
        let db = AppDatabase.inMemory()
        #expect(try await db.lockScreenProbe(osBuild: "26C62") == nil)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        try await db.storeLockScreenProbe(LockScreenProbeRecord(osBuild: "26C62", result: .failed, detail: "space 0", probedAt: when))
        #expect(try await db.lockScreenProbe(osBuild: "26C62")
                == LockScreenProbeRecord(osBuild: "26C62", result: .failed, detail: "space 0", probedAt: when))
        try await db.storeLockScreenProbe(LockScreenProbeRecord(osBuild: "26C62", result: .ok, probedAt: when))
        #expect(try await db.lockScreenProbe(osBuild: "26C62")?.result == .ok)
        try await db.storeLockScreenProbe(LockScreenProbeRecord(osBuild: "26B131", result: .disabledRemote, probedAt: when))
        #expect(try await db.lockScreenProbe(osBuild: "26B131")?.result == .disabledRemote)
        try await db.clearLockScreenProbe(osBuild: "26C62")
        #expect(try await db.lockScreenProbe(osBuild: "26C62") == nil)
        #expect(try await db.lockScreenProbe(osBuild: "26B131") != nil)
    }
}
