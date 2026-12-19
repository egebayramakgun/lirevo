// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation
import Observation
import os
import Platform
import Presentation
import SceneEngine
import UniformTypeIdentifiers

/// Ayarlar penceresinin modeli (M7-T3, docs/ui_ux_brief.md §6). Her değişiklik canlı uygulanır.
///
/// - Sahne alanları etkin sahnede düzenlenir. Etkin sahne hazırsa ilk değişiklik onu "<ad> (edited)" adıyla
///   kopyalar, kopyayı etkinleştirir ve değişikliği oraya yazar (kullanıcı kararı 2026-12-13).
/// - Canlı ayarlar (`SceneApplier.write`) hemen yazılır; dosya 0,4 sn sonra kaydedilir (kaydırıcı sürüklerken her
///   adımda dosya yazılmasın).
/// - Gelişmiş sekmesi uygulama tercihlerini (`visibility.mode`, `display.keepAwake`, `stage.idleMinutes`,
///   `autoHide.*`) doğrudan yazar.
@MainActor
@Observable
final class SettingsModel {
    private(set) var scenes: [LirevoScene] = []
    private(set) var scene: LirevoScene = .cinema
    var lastError: String?

    @ObservationIgnored private let store: SceneStore
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Log.logger(.scene)
    /// Canlı ayar yazıldı (denetleyiciler hemen okusun).
    @ObservationIgnored var onChange: @MainActor () -> Void = {}

    init(store: SceneStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        // Dil ayarı yokken uygulamanın kendi alanında `AppleLanguages` varsa (elle `defaults write` ile verilmiş) onu
        // seçili göster.
        if defaults === UserDefaults.standard, defaults.string(forKey: Self.languageKey) == nil,
           let id = Bundle.main.bundleIdentifier,
           let first = (defaults.persistentDomain(forName: id)?["AppleLanguages"] as? [String])?.first {
            let language: AppLanguage = first.hasPrefix("tr") ? .tr : first.hasPrefix("en") ? .en : .system
            defaults.set(language.rawValue, forKey: Self.languageKey)
        }
        launchLanguage = appLanguage
    }

    func reload() async {
        scenes = await store.all()
        scene = Self.overlayLive(await store.active(), defaults)
    }

    /// Menü ve kısayollardaki geçici değişiklikler (stil, ışık, sözler, kart) ayar penceresinde de görünsün: etkin
    /// sahnenin üstüne canlı ayarlar bindirilir (M7-T5 sonrası elle test bulgusu: pencere kapatılıp açılana kadar eski
    /// değerler görünüyordu). Bir sonraki düzenleme bu değerleri sahneye de yazar.
    static func overlayLive(_ scene: LirevoScene, _ d: UserDefaults) -> LirevoScene {
        var s = scene
        if let style = d.string(forKey: "lyrics.style").flatMap(LirevoScene.Lyrics.Style.init(setting:)) { s.lyrics.style = style }
        if let on = d.object(forKey: "lyrics.enabled") as? Bool { s.lyrics.enabled = on }
        if let on = d.object(forKey: "rim.enabled") as? Bool { s.rim.enabled = on }
        if let show = d.string(forKey: CardSettings.showKey).flatMap(LirevoScene.Card.Show.init(rawValue:)) { s.card.show = show }
        return s
    }

    /// Dışarıdan (menü, kısayol, sahne değişimi) gelen değişiklikten sonra; bekleyen kayıt varken atlanır.
    func refreshFromLive() {
        guard saveTask == nil || saveTask?.isCancelled == true else { return }
        Task { [weak self] in await self?.reload() }
    }

    // MARK: Sahne alanları

    /// Etkin sahnede değişiklik. Hazır sahnede ilk değişiklik yeni kimlikle bir kullanıcı kopyasına geçer; kopya
    /// kayıttan sonra etkinleştirilir. Sonraki değişiklikler aynı kopyaya gider.
    func edit(_ change: (inout LirevoScene) -> Void) {
        var updated = scene
        change(&updated)
        guard updated != scene else { return }
        if scene.builtin {
            let original = scene
            updated.id = SceneStore.newID()
            updated.builtin = false
            updated.name = String(localized: "\(original.localizedName) (edited)")
            pendingActivation = true
            logger.notice("Hazır sahne kopyalanıyor: \(original.id, privacy: .public) → \(updated.id, privacy: .public)")
        }
        scene = updated
        SceneApplier.write(updated, to: defaults)
        onChange()
        scheduleSave()
    }

    @ObservationIgnored private var pendingActivation = false

    private func scheduleSave() {
        saveTask?.cancel()
        let store = store
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            defer { self.saveTask = nil }
            do {
                try await store.save(self.scene)
                if self.pendingActivation {
                    self.pendingActivation = false
                    try await store.setActive(id: self.scene.id)
                }
                self.scenes = await store.all()
            } catch {
                self.lastError = Self.message(for: error)
            }
        }
    }

    /// Testler: bekleyen kopya ve kayıt bitsin.
    func flush() async {
        await saveTask?.value
    }

    // MARK: Sahneler sekmesi

    func activate(_ scene: LirevoScene) {
        Task { [weak self] in
            guard let self else { return }
            await self.flush()
            try? await self.store.setActive(id: scene.id)
            await self.reload()
        }
    }

    func newScene() async {
        do {
            var fresh = LirevoScene(id: SceneStore.newID(), name: String(localized: "New scene"))
            fresh.lyrics.style = .visual
            let created = try await store.duplicate(fresh)
            try await store.setActive(id: created.id)
            await reload()
        } catch { lastError = Self.message(for: error) }
    }

    func duplicate(_ scene: LirevoScene) async {
        do {
            let copy = try await store.duplicate(scene, name: scene.builtin ? scene.localizedName : scene.name)
            try await store.setActive(id: copy.id)
            await reload()
        } catch { lastError = Self.message(for: error) }
    }

    func rename(_ scene: LirevoScene, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scene.builtin, !trimmed.isEmpty else { return }
        var renamed = scene
        renamed.name = trimmed
        do { try await store.save(renamed) } catch { lastError = Self.message(for: error) }
        await reload()
    }

    func delete(_ scene: LirevoScene) async {
        do { try await store.delete(id: scene.id) } catch { lastError = Self.message(for: error) }
        await reload()
    }

    func importScene(from url: URL) async {
        do {
            let imported = try await store.importScene(from: url)
            try await store.setActive(id: imported.id)
            lastError = nil
        } catch SceneFileError.unsupportedSchema {
            lastError = String(localized: "This scene was made with a newer version. Update the app to import it.")
        } catch {
            lastError = String(localized: "This file isn't a valid scene.")
        }
        await reload()
    }

    func export(_ scene: LirevoScene, to url: URL) async {
        do { try await store.export(scene, to: url) } catch { lastError = Self.message(for: error) }
    }

    /// Kullanıcıya gösterilen hata metni (teknik ayrıntı loga; M7-T8: önceden `String(describing:)` İngilizce gösteriliyordu).
    nonisolated static func message(for error: any Error) -> String {
        switch error {
        case SceneStoreError.builtinIsReadOnly: String(localized: "Built-in scenes can't be changed. Duplicate it first.")
        case SceneStoreError.notFound: String(localized: "That scene no longer exists.")
        case SceneFileError.unsupportedSchema: String(localized: "This scene was made with a newer version. Update the app to import it.")
        case SceneFileError.invalid, SceneFileError.unreadable: String(localized: "This file isn't a valid scene.")
        default: String(localized: "The scene couldn't be saved. Check the disk and try again.")
        }
    }

    static var sceneType: UTType { UTType(filenameExtension: LirevoScene.fileExtension) ?? .json }

    // MARK: Gelişmiş sekmesi (uygulama tercihleri)

    var visibilityMode: VisibilityMode {
        get { access(keyPath: \.scene); return VisibilityCoordinator.mode(in: defaults) }
        set { defaults.set(newValue.rawValue, forKey: VisibilityCoordinator.modeKey); touch() }
    }

    /// Fişteyken kare hızı (M8-T1): Akıcı 60 fps, Verimli 30 fps (varsayılan). Pilde her zaman 30.
    var smoothPerformance: Bool {
        get { access(keyPath: \.scene); return defaults.bool(forKey: PowerConditions.smoothKey) }
        set { defaults.set(newValue, forKey: PowerConditions.smoothKey); touch() }
    }

    /// Şu an pilde mi (seçim etkisiz, gri). Güç kaynağı değişince `powerChanged` günceller (gözlemlenir).
    private(set) var onBattery = PowerConditions.current().source == .battery

    /// Güç bütçesi yayınlandığında (fiş/pil değişti) çağrılır.
    func powerChanged(onBattery: Bool) {
        if self.onBattery != onBattery { self.onBattery = onBattery }
    }

    var keepAwake: Bool {
        get { access(keyPath: \.scene); return (defaults.object(forKey: DisplayAwake.enabledKey) as? Bool) ?? true }
        set { defaults.set(newValue, forKey: DisplayAwake.enabledKey); touch() }
    }

    /// 0 = kapalı, 1–30 dk.
    var stageIdleMinutes: Int {
        get { access(keyPath: \.scene); return min(max(defaults.integer(forKey: StageController.idleMinutesKey), 0), 30) }
        set { defaults.set(min(max(newValue, 0), 30), forKey: StageController.idleMinutesKey); touch() }
    }

    func autoHide(_ key: String) -> Bool {
        access(keyPath: \.scene)
        return (defaults.object(forKey: key) as? Bool) ?? true
    }

    func setAutoHide(_ key: String, _ on: Bool) { defaults.set(on, forKey: key); touch() }

    var customAutoHideApps: [String] {
        access(keyPath: \.scene)
        return defaults.stringArray(forKey: AutoHideRules.customKey) ?? []
    }

    func addCustomAutoHide(_ bundleID: String) {
        var list = customAutoHideApps
        guard !list.contains(bundleID) else { return }
        list.append(bundleID)
        defaults.set(list, forKey: AutoHideRules.customKey)
        touch()
    }

    func removeCustomAutoHide(_ bundleID: String) {
        defaults.set(customAutoHideApps.filter { $0 != bundleID }, forKey: AutoHideRules.customKey)
        touch()
    }

    // MARK: Ekranlar (uygulama ayarı)

    func displayRimEnabled(_ uuid: String) -> Bool {
        access(keyPath: \.scene)
        return DisplaySettings(defaults: defaults).rimEnabled(uuid: uuid)
    }

    func setDisplayRim(_ uuid: String, _ on: Bool) {
        var settings = DisplaySettings(defaults: defaults)
        settings.screens[uuid, default: .init()].rim = on
        settings.save(to: defaults)
        touch()
    }

    /// Seçili söz ekranı; seçilmemişse ya da bağlı değilse ana ekran.
    func lyricsScreen(defaultMain: String?) -> String? {
        access(keyPath: \.scene)
        guard let chosen = defaults.string(forKey: DisplaySettings.lyricsScreenKey), DisplaySettings.isConnected(chosen) else { return defaultMain }
        return chosen
    }

    func setLyricsScreen(_ uuid: String) {
        defaults.set(uuid, forKey: DisplaySettings.lyricsScreenKey)
        touch()
    }

    // MARK: Önizle

    /// Sahneyi 5 sn masaüstünde gösterir (`VisibilityCoordinator.preview`).
    @ObservationIgnored var onPreview: @MainActor () -> Void = {}
    /// Kısayollar sekmesi (M7-T5).
    @ObservationIgnored var shortcuts: ShortcutManager?
    /// Onboarding'i yeniden göster (Gelişmiş).
    @ObservationIgnored var onShowOnboarding: @MainActor () -> Void = {}
    /// Deneysel kilit ekranı katmanı (M9-T5, Gelişmiş > Deneysel).
    @ObservationIgnored var lockScreen: LockScreenActivation?
    /// Kilit ekranını kapatır; görünürlük seçimi değiştiyse arayüz yenilenir.
    func disableLockScreen() {
        lockScreen?.disable()
        touch()
    }
    /// Sahne Modu'nu aç (kilit ekranı olmadığında öneri).
    @ObservationIgnored var onOpenStage: @MainActor () -> Void = {}
    func preview() { onPreview() }

    // MARK: Girişte başlat (M7-T9)

    @ObservationIgnored var loginItem: (any LoginItemControlling)?
    /// Kayıt sırasında hata (kısa metin).
    private(set) var loginItemError: String?

    var loginItemStatus: LoginItemStatus {
        access(keyPath: \.scene)
        return loginItem?.status ?? .unavailable
    }

    var launchAtLogin: Bool {
        get { loginItemStatus == .enabled || loginItemStatus == .requiresApproval }
        set {
            guard let loginItem else { return }
            do {
                if newValue { try loginItem.register() } else { try loginItem.unregister() }
                loginItemError = nil
            } catch {
                logger.error("Girişte başlat değiştirilemedi: \(String(describing: error), privacy: .public)")
                loginItemError = String(localized: "Couldn't change the login item. Move the app to the Applications folder and try again.")
            }
            touch()
        }
    }

    func openLoginItemsSettings() { loginItem?.openSystemSettings() }

    // MARK: Dil (uygulamaya özel, sistem dilinden bağımsız)

    enum AppLanguage: String, CaseIterable, Identifiable {
        case system, en, tr
        var id: String { rawValue }
    }

    static let languageKey = "app.language"

    /// Seçilen dil `app.language`'da tutulur ve uygulamanın kendi `AppleLanguages` değerine yazılır (genel alandaki
    /// sistem dili okunmaz; "Sistemle aynı" uygulamanın değerini kaldırır).
    var appLanguage: AppLanguage {
        get {
            access(keyPath: \.scene)
            return defaults.string(forKey: Self.languageKey).flatMap(AppLanguage.init(rawValue:)) ?? .system
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.languageKey)
            if newValue == .system { defaults.removeObject(forKey: "AppleLanguages") } else { defaults.set([newValue.rawValue], forKey: "AppleLanguages") }
            languageChanged = newValue != launchLanguage
            touch()
        }
    }

    /// Açılıştaki dil (değişiklik yeniden başlatınca geçerli olur).
    @ObservationIgnored private var launchLanguage = AppLanguage.system
    /// Dil değişti, yeniden başlatma bekliyor.
    private(set) var languageChanged = false
    @ObservationIgnored var onRestart: @MainActor () -> Void = {}

    /// Tercih değişti: gözlemciler yenilensin, denetleyiciler okusun.
    private func touch() {
        withMutation(keyPath: \.scene) {}
        onChange()
    }
}

extension LirevoScene {
    /// Hazır sahne adları yerelleştirilir.
    nonisolated var localizedName: String { builtin ? String(localized: String.LocalizationValue(name)) : name }
}
