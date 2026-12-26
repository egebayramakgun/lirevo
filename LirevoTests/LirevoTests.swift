// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import AppKit
import Core
import Language
import Foundation
import NowPlaying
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

        // Spotify ve Müzik gerçek kaynaklarla gelir; örnekler yalnız henüz yazılmamış alt sistemler.
        #expect(model.entries.map(\.id) == [.updates])   // Güç (M4-T7), söz (M5-T9) ve kilit ekranı (M9-T3) gerçek servislerle gelir
        #expect(model.needsAttention)  // örnek Güncellemeler servisi `unavailable`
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

    /// Söz servisi sağlık aynı kalırken (`ok`) açıklama değiştiğinde de `HealthChanged` yayınlar; görünüm yenilensin
    /// diye her olayda `revision` artmalı (M5-T9 elle test bulgusu: "Söz kaynağı" satırı eski şarkıda kalıyordu).
    @Test func modelRevisionAdvancesWhenHealthIsUnchanged() async {
        let bus = EventBus()
        let registry = HealthRegistry()
        await registry.register(SampleHealthService(id: .lyrics, health: .ok, eventBus: bus))
        let model = SystemStatusModel(registry: registry, eventBus: bus)
        model.startObserving()
        defer { model.stopObserving() }
        await model.refresh()
        let before = model.revision

        bus.publish(HealthChanged(subsystem: .lyrics, state: .ok))

        #expect(await eventually { model.revision > before })
        #expect(model.entries.first?.state == .ok)
    }

    @Test func releaseConfigurationRegistersOnlyRealServices() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LirevoAppTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageLocations(appName: "Test", applicationSupportRoot: root, cachesRoot: root)

        // Gerçek oynatıcılara dokunmamak için sahte kaynaklar.
        let spotify = MockSource(player: .spotify, timeline: MockTimeline([]))
        let music = MockSource(player: .music, timeline: MockTimeline([]))
        let environment = AppEnvironment(
            storage: storage, includeSampleServices: false, nowPlayingSources: [spotify, music],
            audioSource: SilentCaptureSource(), defaults: Self.isolatedDefaults())

        #expect(!environment.usesSampleServices)
        #expect(environment.database.isPersistent)
        let registered = await eventually {
            environment.systemStatus.entries.map(\.id) == [.spotify, .music, .systemAudio, .lyrics, .palette, .symbols, .rimLight, .power, .lockScreen, .capabilities, .persistence]
        }
        #expect(registered)
        #expect(FileManager.default.fileExists(atPath: storage.databaseURL.path(percentEncoded: false)))
        await environment.nowPlaying.stop()
        await environment.database.stopMaintenanceSchedule()
    }

    @Test func playerRowOffersPermissionActions() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LirevoAppTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageLocations(appName: "Test", applicationSupportRoot: root, cachesRoot: root)
        let environment = AppEnvironment(
            storage: storage, includeSampleServices: false,
            nowPlayingSources: [MockSource(player: .spotify, timeline: MockTimeline([]))],
            audioSource: SilentCaptureSource(), defaults: Self.isolatedDefaults())

        func entry(_ id: SubsystemID, _ state: HealthState) -> HealthEntry { HealthEntry(id: id, state: state) }
        let required = PolledPlayerSource.HealthReason.automationRequired
        let denied = PolledPlayerSource.HealthReason.automationDenied
        #expect(environment.statusAction(for: entry(.spotify, .unavailable(reason: required)))?.kind == .allow)
        #expect(environment.statusAction(for: entry(.music, .unavailable(reason: denied)))?.kind == .openSettings)
        // İzinle ilgisi olmayan durumlarda ve oynatıcı olmayan satırlarda düğme yok.
        #expect(environment.statusAction(for: entry(.spotify, .ok)) == nil)
        #expect(environment.statusAction(for: entry(.spotify, .degraded(reason: "timeouts"))) == nil)
        #expect(environment.statusAction(for: entry(.persistence, .unavailable(reason: denied))) == nil)
        // Sistem sesi: izin istenmediyse "İzin ver…", çalarken sessizlikte "Ayarları Aç".
        #expect(environment.statusAction(for: entry(.systemAudio, .unavailable(reason: AudioAnalysisService.HealthReason.notRequested)))?.kind == .allow)
        #expect(environment.statusAction(for: entry(.systemAudio, .degraded(reason: AudioAnalysisService.HealthReason.silent)))?.kind == .openSettings)
        #expect(environment.statusAction(for: entry(.systemAudio, .ok)) == nil)
        await environment.nowPlaying.stop()
        await environment.database.stopMaintenanceSchedule()
    }

    @Test func trackOffsetStoreRoundTripsThroughDatabase() async {
        let store = DatabaseTrackOffsetStore(database: AppDatabase.inMemory())
        let track = Track(source: .spotify, sourceTrackID: "spotify:track:x", title: "Song", artist: "Band", duration: 200)
        #expect(await store.offset(for: track) == nil)
        await store.setOffset(-0.3, for: track)
        #expect(await store.offset(for: track) == -0.3)
        await store.trackPlayed(track)
        #expect(await store.offset(for: track) == -0.3)
    }

    @Test func bundleDeclaresAppleEventsUsage() {
        let english = Bundle.main.object(forInfoDictionaryKey: "NSAppleEventsUsageDescription") as? String
        #expect(english?.isEmpty == false)
        // Ürün adı geçmez (karar: "Bu uygulama…").
        #expect(english?.contains(AppInfo.current.name) == false)
    }

    @Test func knownSubsystemsHaveTranslatedNames() throws {
        let known: [SubsystemID] = [
            .spotify, .music, .systemAudio, .lyrics, .palette, .symbols, .rimLight,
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

/// Uygulama testlerinde gerçek sistem sesine dokunmayan kaynak.
final class SilentCaptureSource: AudioCaptureSource, @unchecked Sendable {
    func start(writer: AudioRingWriter) throws {}
    func stop() {}
}

extension SystemStatusTests {
    /// Gerçek uygulamanın tercihlerinden (ör. sistem sesi izni) etkilenmemek için.
    static func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "LirevoTests.\(UUID().uuidString)")!
    }
}
