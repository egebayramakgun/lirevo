// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import GRDB
import os

/// Yerel SQLite veritabanı (docs/backend_schema.md §2, docs/trd.md §5).
///
/// Dayanıklılık (docs/app_flow.md §13): Dosya açılamaz veya migration başarısız olursa uygulama
/// çökmez. Bellek içi geçici bir veritabanına geçilir ve sağlık `degraded` olur; önbellekler o
/// oturum boyunca çalışır ama kalıcı olmaz. Sorunlu dosyaya dokunulmaz (`track_offset` korunur).
public actor AppDatabase: HealthReporting {
    public nonisolated let id = SubsystemID.persistence

    /// Veri gerçekten diske yazılıyor mu?
    public nonisolated let isPersistent: Bool

    public private(set) var health: HealthState

    private let writer: (any DatabaseWriter)?
    private let eventBus: EventBus?
    private var maintenanceTask: Task<Void, Never>?
    private nonisolated let log = Log.logger(.persistence)

    private init(writer: (any DatabaseWriter)?, isPersistent: Bool, health: HealthState, eventBus: EventBus?) {
        self.writer = writer
        self.isPersistent = isPersistent
        self.health = health
        self.eventBus = eventBus
    }

    // MARK: - Açma

    /// Diskteki veritabanını açar ve migration'ları uygular. Hata fırlatmaz; başarısızlıkta
    /// bellek içi veritabanına düşer.
    public static func open(at url: URL, eventBus: EventBus? = nil) -> AppDatabase {
        let log = Log.logger(.persistence)
        do {
            if FaultInjection.isActive(.badDatabase) { throw CocoaError(.fileReadCorruptFile) }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let pool = try DatabasePool(path: url.path(percentEncoded: false), configuration: configuration())
            try Migrations.migrator.migrate(pool)
            log.info("Database opened")
            return AppDatabase(writer: pool, isPersistent: true, health: .ok, eventBus: eventBus)
        } catch {
            log.error("Persistent database unavailable: \(String(describing: error), privacy: .private)")
            let fallback = inMemoryWriter()
            let state: HealthState = fallback == nil
                ? .unavailable(reason: "database could not be opened")
                : .degraded(reason: "persistent store unavailable; using in-memory database")
            let database = AppDatabase(writer: fallback, isPersistent: false, health: state, eventBus: eventBus)
            eventBus?.publish(HealthChanged(subsystem: .persistence, state: state))
            return database
        }
    }

    /// Bellek içi veritabanı (testler, önizlemeler).
    public static func inMemory(eventBus: EventBus? = nil) -> AppDatabase {
        let writer = inMemoryWriter()
        return AppDatabase(
            writer: writer,
            isPersistent: false,
            health: writer == nil ? .unavailable(reason: "in-memory database could not be created") : .ok,
            eventBus: eventBus
        )
    }

    private static func configuration() -> Configuration {
        var config = Configuration()
        config.label = "AppDatabase"
        config.foreignKeysEnabled = true
        return config
    }

    private static func inMemoryWriter() -> (any DatabaseWriter)? {
        do {
            let queue = try DatabaseQueue(configuration: configuration())
            try Migrations.migrator.migrate(queue)
            return queue
        } catch {
            Log.logger(.persistence).fault("In-memory database failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    // MARK: - Erişim

    public func read<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        guard let writer else { throw AppDatabaseError.unavailable }
        return try await writer.read(block)
    }

    public func write<T: Sendable>(_ block: @Sendable (Database) throws -> T) async throws -> T {
        guard let writer else { throw AppDatabaseError.unavailable }
        return try await writer.write(block)
    }

    /// Uygulanmış migration'lar (teşhis ve testler).
    public func appliedMigrations() async throws -> [String] {
        guard let writer else { throw AppDatabaseError.unavailable }
        return try await writer.read { try Migrations.migrator.appliedIdentifiers($0) }.sorted()
    }

    // MARK: - Bakım (docs/backend_schema.md §2)

    /// Bakım işini bir kez çalıştırır. Hata fırlatmaz; başarısızlıkta sağlık `degraded` olur.
    @discardableResult
    public func runMaintenance(now: Date = Date()) async -> MaintenanceReport? {
        guard let writer else { return nil }
        do {
            let report = try await writer.write { try Maintenance.run($0, now: now) }
            try await writer.writeWithoutTransaction { try $0.execute(sql: "PRAGMA optimize") }
            log.info("Maintenance: \(report.expiredLyricsDocuments, privacy: .public) expired lyrics, \(report.staleTracks, privacy: .public) stale tracks")
            setHealth(isPersistent ? .ok : health)
            return report
        } catch {
            log.error("Maintenance failed: \(String(describing: error), privacy: .private)")
            setHealth(.degraded(reason: "maintenance failed"))
            return nil
        }
    }

    /// Bakımı hemen ve sonra `interval` aralıklarla çalıştırır (açılışta + 24 saatte bir).
    public func startMaintenanceSchedule(interval: Duration = .seconds(24 * 60 * 60)) {
        maintenanceTask?.cancel()
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runMaintenance()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stopMaintenanceSchedule() {
        maintenanceTask?.cancel()
        maintenanceTask = nil
    }

    private func setHealth(_ newValue: HealthState) {
        guard newValue != health else { return }
        health = newValue
        eventBus?.publish(HealthChanged(subsystem: id, state: newValue))
    }
}

public enum AppDatabaseError: Error, Equatable {
    /// Ne kalıcı ne de bellek içi veritabanı oluşturulabildi.
    case unavailable
}
