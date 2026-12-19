// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Palette
import Platform
import Presentation
import Rendering
import SceneEngine
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct SettingsPart2Tests {
    func defaults() -> UserDefaults {
        let name = "SettingsPart2Tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// Söz konumları: orta, alt (ekranın %6'sı yukarıda), köşeler daha dar (%40).
    @Test func lyricsLayout() {
        let screen = CGSize(width: 1728, height: 1117)
        let center = LyricsOverlayController.layout(screen: screen, position: .center, font: 44, contentHeight: 200)
        #expect(abs(center.frame.midX - 864) < 0.5 && abs(center.frame.midY - 558.5) < 0.5 && center.maxWidth == 1728 * 0.7)
        let bottom = LyricsOverlayController.layout(screen: screen, position: .bottom, font: 44, contentHeight: 200)
        #expect(abs(bottom.frame.minY - 1117 * 0.06) < 0.5)
        let left = LyricsOverlayController.layout(screen: screen, position: .bottomLeft, font: 44, contentHeight: 200)
        let right = LyricsOverlayController.layout(screen: screen, position: .bottomRight, font: 44, contentHeight: 200)
        #expect(left.maxWidth == 1728 * 0.4 && left.frame.minX < 100 && right.frame.maxX > 1628)
    }

    /// Sahnenin yazı, konum ve renk alanları canlı ayarlara yazılır; söz denetleyicisi yazıyı ve konumu uygular.
    @Test func typographyReachesTheOverlay() {
        let d = defaults()
        var scene = LirevoScene.cinema
        scene.lyrics.font = .newYork
        scene.lyrics.weight = .bold
        scene.lyrics.size = .XL
        scene.lyrics.position = .bottomRight
        scene.color.mode = .manual
        scene.color.manual.highlight = "#00FF00"
        SceneApplier.write(scene, to: d)
        #expect(d.string(forKey: "lyrics.font") == "newYork" && d.string(forKey: "lyrics.position") == "bottomRight")
        #expect(d.string(forKey: "color.mode") == "manual" && d.string(forKey: "color.manual.highlight") == "#00FF00")

        let c = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, defaults: d, reduceMotion: { false })
        defer { c.stop() }
        c.reloadStyle()
        #expect(c.model.appearance.fontFamily == .newYork && c.model.appearance.fontWeight == .bold && c.model.appearance.fontSize == 54)
        #expect(c.position == .bottomRight)

        let colors = ColorSettings(defaults: d)
        #expect(colors.manualPalette?.highlight == OKLab(hex: "#00FF00"))
        d.set("album", forKey: "color.mode")
        #expect(ColorSettings(defaults: d).manualPalette == nil)
    }

    /// Ekran ayarları: ışık ekran başına kapatılır; söz ekranı seçilir, bağlı değilse ana ekran.
    @Test func displaySettings() async {
        let d = defaults()
        let model = SettingsModel(store: SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "d-\(UUID().uuidString)"),
                                                    defaults: d, eventBus: EventBus()), defaults: d)
        let main = DisplaySettings.connected().first { $0.isMain }
        let uuid = try? #require(main?.uuid)
        guard let uuid else { return }
        #expect(model.displayRimEnabled(uuid))
        model.setDisplayRim(uuid, false)
        #expect(!model.displayRimEnabled(uuid) && !DisplaySettings(defaults: d).rimEnabled(uuid: uuid))
        model.setLyricsScreen("00000000-0000-0000-0000-000000000000")       // bağlı değil
        #expect(model.lyricsScreen(defaultMain: uuid) == uuid)
        model.setLyricsScreen(uuid)
        #expect(model.lyricsScreen(defaultMain: nil) == uuid)

        // Işık o ekranda kurulmaz.
        let overlay = OverlayController(eventBus: EventBus(), idleDelay: .seconds(30), defaults: d)
        defer { overlay.stop() }
        overlay.playbackChanged(.playing)
        #expect(overlay.screens[main!.id] == nil)
    }

    /// Önizle: boştayken ve yalnız Sahne modunda da 5 sn (testte kısa) masaüstünde gösterir.
    @Test func previewShowsTemporarily() async throws {
        let d = defaults()
        d.set("stageOnly", forKey: VisibilityCoordinator.modeKey)
        var outputs: [VisibilityOutput] = []
        let c = VisibilityCoordinator(eventBus: EventBus(), defaults: d) { outputs.append($0) }
        c.preview(seconds: 0.2)
        #expect(c.policy.state == .desktopVisible && outputs.last?.preview == true)
        await waitUntil { c.policy.state == .idle }
        #expect(c.policy.state == .idle && outputs.last?.preview == false)

        let overlay = OverlayController(eventBus: EventBus(), idleDelay: .seconds(30), defaults: defaults())
        defer { overlay.stop() }
        overlay.forced = true
        #expect(overlay.rim.isVisible)                                          // çalmasa da
        overlay.forced = false
        #expect(!overlay.rim.isVisible)
    }
}

extension SettingsPart2Tests {
    @Test func saturationLabel() {
        #expect(ColorsSection.percent(0) == "0%" && ColorsSection.percent(-0.001) == "0%")
        #expect(ColorsSection.percent(0.15) == "+15%" && ColorsSection.percent(-0.2) == "-20%")
    }
}

extension SettingsPart2Tests {
    /// Ekran yapısı değişince söz pencereleri tümden yeniden kurulur: seçili ekran çıkarılınca ana ekrana geçer
    /// (M7-T3 elle test bulgusu: ana ekranda söz hiç kurulmadığı için gelmiyordu).
    @Test func lyricsReturnToMainWhenScreenRemoved() async throws {
        let d = defaults()
        d.set("00000000-0000-0000-0000-000000000000", forKey: DisplaySettings.lyricsScreenKey)  // bağlı olmayan ekran
        let c = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, defaults: d, reduceMotion: { false })
        defer { c.stop() }
        c.trackChanged("A")
        c.playbackChanged(.playing, trackID: "A")
        c.lyricsReady(LyricsOverlayControllerTests.document("A"))
        #expect(c.windows.allPanels.count == 1)
        // Ekran çıkarılmış gibi: yönetici yalnız değişenleri kurar, ana ekranın girdisi boş kalır.
        c.windows.rebuild(for: [])
        #expect(c.windows.allPanels.isEmpty && c.windows.isVisible)
        c.screensChanged()
        try await Task.sleep(for: .milliseconds(50))
        #expect(c.windows.allPanels.count == 1)
        #expect(c.windows.allPanels.first?.frame.minX ?? -1 >= 0)                  // ana ekranda
    }
}

extension SettingsPart2Tests {
    /// Kelime simgeleri ayarı söz katmanına ulaşır (önceden iletilmiyordu).
    @Test func iconsToggleReachesOverlay() async {
        let d = defaults()
        var scene = LirevoScene.cinema
        scene.lyrics.icons.enabled = false
        SceneApplier.write(scene, to: d)
        #expect(d.object(forKey: LyricsOverlayController.iconsKey) as? Bool == false)
        let c = LyricsOverlayController(eventBus: EventBus(), position: { 1.5 }, defaults: d, reduceMotion: { false })
        defer { c.stop() }
        c.model.icons = LyricsIconSet(trackID: "A", lines: [])
        d.set(true, forKey: LyricsOverlayController.iconsKey)
        c.reloadStyle()
        d.set(false, forKey: LyricsOverlayController.iconsKey)
        c.reloadStyle()
        #expect(c.model.icons == nil)
    }

    /// Ayar penceresi menü/kısayoldaki geçici değişiklikleri gösterir.
    @Test func settingsShowLiveOverrides() async {
        let d = defaults()
        let store = SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString)"), defaults: d, eventBus: EventBus())
        let model = SettingsModel(store: store, defaults: d)
        await model.reload()
        #expect(model.scene.lyrics.style == .fisheye)                       // Sinema
        d.set("ship", forKey: "lyrics.style")
        d.set(false, forKey: "rim.enabled")
        await model.reload()
        #expect(model.scene.lyrics.style == .ship && !model.scene.rim.enabled && model.scene.builtin)
    }
}

extension SettingsPart2Tests {
    /// M8-T1: fişteyken kare hızı seçimi (varsayılan Verimli); kayıt güç bütçesinin okuduğu anahtara.
    @Test func performanceSetting() {
        let d = defaults()
        let model = SettingsModel(store: SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "perf-\(UUID().uuidString)"),
                                                    defaults: d, eventBus: EventBus()), defaults: d)
        #expect(!model.smoothPerformance)
        model.smoothPerformance = true
        #expect(d.bool(forKey: PowerConditions.smoothKey))
        model.smoothPerformance = false
        #expect(!d.bool(forKey: PowerConditions.smoothKey))
        model.powerChanged(onBattery: true)
        #expect(model.onBattery)
        model.powerChanged(onBattery: false)
        #expect(!model.onBattery)
    }

    /// Uygulama dili sistemden bağımsız seçilir; yeniden başlatma gerektiği gösterilir; "Sistemle aynı" geri alır.
    @Test func appLanguageSetting() {
        let d = defaults()
        let model = SettingsModel(store: SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "lang-\(UUID().uuidString)"),
                                                    defaults: d, eventBus: EventBus()), defaults: d)
        #expect(model.appLanguage == .system && !model.languageChanged)
        model.appLanguage = .tr
        #expect(d.stringArray(forKey: "AppleLanguages") == ["tr"] && model.languageChanged)
        model.appLanguage = .system
        #expect(d.persistentDomain(forName: "unused") == nil)
        #expect(!model.languageChanged && d.string(forKey: SettingsModel.languageKey) == "system")
    }
}

@MainActor
final class FakeLoginItem: LoginItemControlling {
    var status: LoginItemStatus = .disabled
    var fail = false
    var opened = 0
    struct Failure: Error {}
    func register() throws { if fail { throw Failure() }; status = .enabled }
    func unregister() throws { if fail { throw Failure() }; status = .disabled }
    func openSystemSettings() { opened += 1 }
}

extension SettingsPart2Tests {
    /// M7-T9: girişte aç sistemden okunur; açma/kapama, onay bekleyen durum ve hata.
    @Test func launchAtLogin() {
        let d = defaults()
        let model = SettingsModel(store: SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "login-\(UUID().uuidString)"),
                                                    defaults: d, eventBus: EventBus()), defaults: d)
        #expect(model.loginItemStatus == .unavailable)                      // servis yok
        let fake = FakeLoginItem()
        model.loginItem = fake
        #expect(!model.launchAtLogin)
        model.launchAtLogin = true
        #expect(fake.status == .enabled && model.launchAtLogin && model.loginItemError == nil)
        fake.status = .requiresApproval                                      // kullanıcı Ayarlar'da kapattı
        #expect(model.launchAtLogin && model.loginItemStatus == .requiresApproval)
        model.openLoginItemsSettings()
        #expect(fake.opened == 1)
        fake.fail = true
        model.launchAtLogin = false
        #expect(model.loginItemError != nil)
    }
}
