// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation
import Persistence
import Testing
@testable import Lirevo

/// M1-T2: Menü çubuğu uygulaması iskeleti.
@MainActor
@Suite struct MenuBarAppTests {
    @Test func infoPlistHidesDockIcon() {
        let value = Bundle.main.object(forInfoDictionaryKey: "LSUIElement")
        #expect((value as? Bool) == true || (value as? String) == "1" || (value as? String) == "YES")
    }

    @Test func runsAsAccessoryApp() {
        #expect(NSApplication.shared.activationPolicy() == .accessory)
    }

    @Test func appInfoComesFromBuildSettings() {
        let info = AppInfo.current
        #expect(!info.name.isEmpty)
        #expect(info.bundleIdentifier == Bundle.main.bundleIdentifier)
        #expect(info.website?.scheme == "https")
    }

    @Test func panelWidthMatchesBrief() {
        #expect(MenuPanelView.width == 340)
    }
}

/// CLAUDE.md: Kullanıcıya görünen her metin TR + EN.
@Suite struct LocalizationTests {
    private func keys(for language: String) throws -> Set<String> {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let table = try #require(Bundle(path: path)?.path(forResource: "Localizable", ofType: "strings"))
        let dict = try #require(NSDictionary(contentsOfFile: table) as? [String: String])
        return Set(dict.keys)
    }

    @Test func turkishAndEnglishHaveSameKeys() throws {
        let en = try keys(for: "en")
        let tr = try keys(for: "tr")
        #expect(!en.isEmpty)
        #expect(en == tr)
    }

    @Test func turkishIsActuallyTranslated() throws {
        let path = try #require(Bundle.main.path(forResource: "tr", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        #expect(bundle.localizedString(forKey: "Quit", value: nil, table: nil) == "Çıkış")
    }
}

/// M1-T5: Sistem Durumu iskeleti.
@MainActor
@Suite struct SystemStatusTests {
    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func modelListsRegisteredServicesInOrder() async {
        let bus = EventBus()
        let registry = HealthRegistry()
        for service in SampleHealthServices.make(eventBus: bus) { await registry.register(service) }
        let model = SystemStatusModel(registry: registry, eventBus: bus)

        await model.refresh()

        #expect(model.entries.map(\.id) == [.spotify, .music, .systemAudio, .lyrics, .lockScreen, .power, .updates])
        #expect(model.needsAttention)  // örnek Müzik servisi `unavailable`
    }

    @Test func modelUpdatesOnHealthChanged() async {
        let bus = EventBus()
        let registry = HealthRegistry()
        let service = SampleHealthService(id: .lyrics, health: .ok, eventBus: bus)
        await registry.register(service)
        let model = SystemStatusModel(registry: registry, eventBus: bus)
        model.startObserving()
        defer { model.stopObserving() }
        await model.refresh()
        #expect(!model.needsAttention)

        await service.set(.unavailable(reason: "test"))

        #expect(await eventually { model.needsAttention })
        #expect(model.entries.first?.state == .unavailable(reason: "test"))
    }

    @Test func releaseConfigurationRegistersOnlyRealServices() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LirevoAppTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageLocations(appName: "Test", applicationSupportRoot: root, cachesRoot: root)

        let environment = AppEnvironment(storage: storage, includeSampleServices: false)

        #expect(!environment.usesSampleServices)
        #expect(environment.database.isPersistent)
        let registered = await eventually {
            environment.systemStatus.entries.map(\.id) == [.persistence]
        }
        #expect(registered)
        #expect(FileManager.default.fileExists(atPath: storage.databaseURL.path(percentEncoded: false)))
        await environment.database.stopMaintenanceSchedule()
    }

    @Test func knownSubsystemsHaveTranslatedNames() throws {
        let known: [SubsystemID] = [
            .spotify, .music, .systemAudio, .lyrics, .palette, .rimLight,
            .lockScreen, .power, .persistence, .updates, .capabilities,
        ]
        let path = try #require(Bundle.main.path(forResource: "tr", ofType: "lproj"))
        let turkish = try #require(Bundle(path: path))
        for id in known {
            let resource = try #require(SubsystemID.displayNames[id], "\(id) için ad yok")
            let translated = turkish.localizedString(forKey: resource.key, value: nil, table: nil)
            #expect(translated != resource.key, "\(id) Türkçeye çevrilmemiş")
        }
    }
}
