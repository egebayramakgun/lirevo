// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import GRDB
import Testing
@testable import Persistence

@Suite struct AppDatabaseTests {
    @Test func opensOnDiskAndKeepsDataAcrossReopen() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "nested/test.sqlite")

        let first = AppDatabase.open(at: url)
        #expect(first.isPersistent)
        #expect(await first.health == .ok)
        #expect(try await first.appliedMigrations() == Migrations.identifiers)
        try await first.write { try Fixture.insertTrack($0, id: "a", lastPlayedAt: 1) }

        let second = AppDatabase.open(at: url)
        #expect(second.isPersistent)
        #expect(try await second.read { try Fixture.count($0, "track") } == 1)
    }

    @Test func fallsBackToMemoryWhenTheFileCannotBeOpened() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Üst "klasör" aslında bir dosya: veritabanı oluşturulamaz.
        let blocker = folder.appending(path: "blocker")
        try Data("x".utf8).write(to: blocker)
        let bus = EventBus()
        let events = bus.subscribe(to: HealthChanged.self)

        let database = AppDatabase.open(at: blocker.appending(path: "test.sqlite"), eventBus: bus)

        #expect(!database.isPersistent)
        let health = await database.health
        #expect(health.isOperational)
        #expect(health.label == "degraded")
        // Bellek içi veritabanı kullanılabilir durumda.
        try await database.write { try Fixture.insertTrack($0, id: "a", lastPlayedAt: 1) }
        #expect(try await database.read { try Fixture.count($0, "track") } == 1)

        var iterator = events.makeAsyncIterator()
        let event = await iterator.next()
        #expect(event?.subsystem == .persistence)
        #expect(event?.state == health)
    }

    @Test func inMemoryDatabaseIsMigrated() async throws {
        let database = AppDatabase.inMemory()
        #expect(await database.health == .ok)
        #expect(try await database.appliedMigrations() == Migrations.identifiers)
    }
}

@Suite struct StorageLocationsTests {
    @Test func derivesPathsFromTheAppName() {
        let root = URL(filePath: "/tmp/support", directoryHint: .isDirectory)
        let caches = URL(filePath: "/tmp/caches", directoryHint: .isDirectory)
        let locations = StorageLocations(appName: "Example", applicationSupportRoot: root, cachesRoot: caches)
        #expect(locations.applicationSupport.path(percentEncoded: false) == "/tmp/support/Example/")
        #expect(locations.databaseURL.lastPathComponent == "example.sqlite")
        #expect(locations.scenesDirectory.path(percentEncoded: false) == "/tmp/support/Example/scenes/")
        #expect(locations.artworkCacheDirectory.path(percentEncoded: false) == "/tmp/caches/Example/artwork/")
    }

    @Test func currentUsesTheBundleName() {
        #expect(StorageLocations.current.applicationSupport.lastPathComponent == AppInfo.current.name)
    }
}
