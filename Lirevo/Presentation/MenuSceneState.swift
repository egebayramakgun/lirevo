// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import Presentation
import SceneEngine

/// Menü panelinin sahne, hızlı geçiş ve stil durumu (M7-T2, docs/ui_ux_brief.md §4).
@MainActor
@Observable
final class MenuSceneState {
    private(set) var scenes: [LirevoScene] = []
    private(set) var activeID = LirevoScene.defaultID
    private(set) var rimOn = true
    private(set) var lyricsOn = true
    private(set) var cardOn = true
    private(set) var style = LirevoScene.Lyrics.Style.visual

    @ObservationIgnored private let store: SceneStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Ayar değişti: denetleyiciler hemen okusun (her saniyeki yoklamayı beklemeden).
    @ObservationIgnored var onChange: @MainActor () -> Void = {}
    @ObservationIgnored var openStage: @MainActor () -> Void = {}

    init(store: SceneStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
        refresh()
    }

    /// Panel açılınca: sahne listesi ve geçerli ayarlar.
    func refresh() {
        rimOn = (defaults.object(forKey: "rim.enabled") as? Bool) ?? true
        lyricsOn = (defaults.object(forKey: "lyrics.enabled") as? Bool) ?? true
        cardOn = CardSettings(defaults: defaults).show == .always
        style = defaults.string(forKey: "lyrics.style").flatMap(LirevoScene.Lyrics.Style.init(rawValue:)) ?? .visual
        let store = store
        Task { [weak self] in
            let scenes = await store.all()
            let active = await store.active()
            self?.scenes = scenes
            self?.activeID = active.id
        }
    }

    func select(_ scene: LirevoScene) {
        activeID = scene.id
        // Düğmeler hemen sahneyi göstersin: ayarlar `SceneApplier` tarafından olayla, biraz sonra yazılır
        // (M7-T2 elle test bulgusu: menü bir önceki durumu gösteriyordu).
        rimOn = scene.rim.enabled
        lyricsOn = scene.lyrics.enabled
        cardOn = scene.card.show == .always
        style = scene.lyrics.style
        let store = store
        Task { try? await store.setActive(id: scene.id) }       // SceneApplier ayarları yazar, sonra `refresh`
    }

    func setRim(_ on: Bool) { rimOn = on; defaults.set(on, forKey: "rim.enabled"); onChange() }
    func setLyrics(_ on: Bool) { lyricsOn = on; defaults.set(on, forKey: "lyrics.enabled"); onChange() }

    /// Kart düğmesi masaüstü kartını açar/kapatır (kullanıcı kararı 2026-12-13): açık = `always` (masaüstü dahil);
    /// kapalı = sahnenin değeri, sahne de `always` ise `lockedAndStage` (Sahne Modu ve kilitte kalır).
    func setCard(_ on: Bool) {
        cardOn = on
        let sceneValue = scenes.first { $0.id == activeID }.flatMap { CardVisibility(rawValue: $0.card.show.rawValue) } ?? .lockedAndStage
        let value: CardVisibility = on ? .always : (sceneValue == .always ? .lockedAndStage : sceneValue)
        defaults.set(value.rawValue, forKey: CardSettings.showKey)
        onChange()
    }

    /// Kısayol (⌃⌥⌘L): sıradaki söz stili.
    func nextStyle() {
        let all = LirevoScene.Lyrics.Style.allCases
        setStyle(all[((all.firstIndex(of: style) ?? 0) + 1) % all.count])
    }

    /// Kısayol (⌃⌥⌘N): sıradaki sahne (hazırlar ve kullanıcı sahneleri).
    func nextScene() {
        let store = store
        Task { [weak self] in
            let scenes = await store.all()
            let active = await store.active()
            guard !scenes.isEmpty, let self else { return }
            let index = scenes.firstIndex { $0.id == active.id } ?? -1
            self.select(scenes[(index + 1) % scenes.count])
        }
    }

    func setStyle(_ style: LirevoScene.Lyrics.Style) {
        self.style = style
        defaults.set(style.rawValue, forKey: "lyrics.style")
        onChange()
    }
}
