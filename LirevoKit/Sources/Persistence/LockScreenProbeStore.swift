// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB

/// `lockscreen_probe` satırı (docs/backend_schema.md §2): kilit ekranı öz-testinin OS build başına sonucu (M9-T2).
public struct LockScreenProbeRecord: Sendable, Equatable {
    public enum Result: String, Sendable {
        case ok
        case failed
        case disabledRemote = "disabled_remote"
    }

    public var osBuild: String
    public var result: Result
    /// Teşhis metni (kişisel veri içermez).
    public var detail: String?
    public var probedAt: Date

    public init(osBuild: String, result: Result, detail: String? = nil, probedAt: Date = Date()) {
        self.osBuild = osBuild
        self.result = result
        self.detail = detail
        self.probedAt = probedAt
    }
}

extension AppDatabase {
    public func lockScreenProbe(osBuild: String) async throws -> LockScreenProbeRecord? {
        try await read { (db: Database) throws -> LockScreenProbeRecord? in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM lockscreen_probe WHERE os_build = ?", arguments: [osBuild]),
                  let result = LockScreenProbeRecord.Result(rawValue: row["result"]) else { return nil }
            let seconds: Int64 = row["probed_at"]
            return LockScreenProbeRecord(osBuild: row["os_build"], result: result, detail: row["detail"],
                                         probedAt: Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
    }

    /// Aynı build için önceki sonucun yerine yazar.
    public func storeLockScreenProbe(_ record: LockScreenProbeRecord) async throws {
        try await write { (db: Database) throws -> Void in
            try db.execute(
                sql: """
                    INSERT INTO lockscreen_probe (os_build, result, detail, probed_at) VALUES (?, ?, ?, ?)
                    ON CONFLICT(os_build) DO UPDATE SET
                        result = excluded.result, detail = excluded.detail, probed_at = excluded.probed_at
                    """,
                arguments: [record.osBuild, record.result.rawValue, record.detail, Int64(record.probedAt.timeIntervalSince1970)])
        }
    }

    /// Kalıcı devre dışılığı kaldırır (ör. kullanıcı "yeniden dene" der ya da build allowlist'e yeni girer).
    public func clearLockScreenProbe(osBuild: String) async throws {
        try await write { (db: Database) throws -> Void in
            try db.execute(sql: "DELETE FROM lockscreen_probe WHERE os_build = ?", arguments: [osBuild])
        }
    }
}
