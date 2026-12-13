// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Palette
import SceneEngine

/// Etkin sahneyi canlı ayarlara yazar (M7-T2). Denetleyiciler bu ayarları zaten okuyor (`rim.*`, `motion.*`,
/// `lyrics.*`, `card.*`); menüdeki hızlı geçişler ve stil seçici aynı anahtarları değiştirir.
///
/// - Sahne seçilince bütün alanları yazılır; menüdeki değişiklikler sahne değişene kadar geçici geçersiz kılmadır
///   (hazır sahneler değiştirilemez). Uygulama yeniden açılınca, sahne değişmediyse geçersiz kılmalar korunur
///   (`scene.appliedId`).
/// - Henüz uygulanmayan sahne alanları: söz yazı tipi, ağırlık, boyut, konum, çeviri, romanizasyon, elle renkler,
///   doygunluk, sallanma (ayar arayüzüyle, M7-T3).
@MainActor
final class SceneApplier {
    static let appliedKey = "scene.appliedId"

    private let store: SceneStore
    private let defaults: UserDefaults
    private let eventBus: EventBus
    private var task: Task<Void, Never>?
    private let logger = Log.logger(.scene)
    /// Ayarlar yazıldı (denetleyiciler hemen yeniden okusun).
    var onApplied: (@MainActor () -> Void)?

    init(store: SceneStore, defaults: UserDefaults, eventBus: EventBus) {
        self.store = store
        self.defaults = defaults
        self.eventBus = eventBus
    }

    func start() {
        guard task == nil else { return }
        let changes = eventBus.subscribe(to: SceneChanged.self)
        let store = store
        task = Task { [weak self] in
            let active = await store.active()
            if let self, self.defaults.string(forKey: Self.appliedKey) != active.id { self.apply(active) }
            for await change in changes { self?.apply(change.scene) }
        }
    }

    func stop() { task?.cancel() }

    func apply(_ scene: LirevoScene) {
        Self.write(scene, to: defaults)
        logger.notice("Sahne uygulandı: \(scene.id, privacy: .public)")
        onApplied?()
    }

    static func write(_ scene: LirevoScene, to d: UserDefaults) {
        d.set(scene.id, forKey: appliedKey)
        d.set(scene.lyrics.enabled, forKey: "lyrics.enabled")
        d.set(scene.lyrics.style.rawValue, forKey: "lyrics.style")
        d.set(scene.lyrics.icons.preferEmoji, forKey: "lyrics.preferEmoji")
        d.set(scene.lyrics.icons.enabled, forKey: "lyrics.icons")
        d.set(scene.lyrics.font.rawValue, forKey: "lyrics.font")
        d.set(scene.lyrics.weight.rawValue, forKey: "lyrics.weight")
        d.set(scene.lyrics.size.rawValue, forKey: "lyrics.size")
        d.set(scene.lyrics.position.rawValue, forKey: "lyrics.position")
        d.set(scene.color.mode.rawValue, forKey: "color.mode")
        d.set(scene.color.saturationBoost, forKey: "color.saturationBoost")
        for (key, hex) in [("lyric", scene.color.manual.lyric), ("highlight", scene.color.manual.highlight),
                           ("secondary", scene.color.manual.secondary), ("rimPrimary", scene.color.manual.rimPrimary),
                           ("rimSecondary", scene.color.manual.rimSecondary)] {
            d.set(hex, forKey: "color.manual.\(key)")
        }
        d.set(scene.rim.enabled, forKey: "rim.enabled")
        d.set(scene.rim.animation.rawValue, forKey: "rim.animation")
        d.set(scene.rim.softFlash, forKey: "rim.softFlash")
        d.set(scene.rim.flashLimit, forKey: "rim.flashLimit")
        d.set(scene.rim.thickness, forKey: "rim.thickness")
        d.set(scene.rim.glow, forKey: "rim.glow")
        d.set(scene.rim.intensity, forKey: "rim.intensity")
        d.set(Double(scene.rim.gradient.stops), forKey: "rim.stops")
        d.set(scene.rim.gradient.ratio, forKey: "rim.ratio")
        d.set(scene.motion.beatWeight, forKey: "motion.beatWeight")
        d.set(scene.motion.wordWeight, forKey: "motion.wordWeight")
        d.set(scene.card.show.rawValue, forKey: CardSettings.showKey)
        d.set(scene.card.position.rawValue, forKey: CardSettings.positionKey)
        d.set(scene.card.size.rawValue, forKey: CardSettings.sizeKey)
        d.set(scene.card.controls, forKey: CardSettings.controlsKey)
    }
}

/// Sahnenin renk ayarları canlı kopyası (`color.*`, M7-T3): albüm ya da elle, doygunluk.
struct ColorSettings: Equatable {
    var manual: Bool
    var saturationBoost: Double
    var lyric, highlight, secondary, rimPrimary, rimSecondary: String

    init(defaults d: UserDefaults) {
        manual = d.string(forKey: "color.mode") == "manual"
        saturationBoost = min(max(d.double(forKey: "color.saturationBoost"), -0.5), 0.5)
        let fallback = LirevoScene.Color.Manual()
        func hex(_ key: String, _ value: String) -> String { d.string(forKey: "color.manual.\(key)") ?? value }
        lyric = hex("lyric", fallback.lyric)
        highlight = hex("highlight", fallback.highlight)
        secondary = hex("secondary", fallback.secondary)
        rimPrimary = hex("rimPrimary", fallback.rimPrimary)
        rimSecondary = hex("rimSecondary", fallback.rimSecondary)
    }

    /// Elle palet; bozuk renk varsa `nil` (albüm renkleri kalır).
    var manualPalette: ResolvedPalette? {
        guard manual, let l = OKLab(hex: lyric), let h = OKLab(hex: highlight), let s = OKLab(hex: secondary),
              let p = OKLab(hex: rimPrimary), let r = OKLab(hex: rimSecondary) else { return nil }
        return ResolvedPalette(lyric: l, highlight: h, secondary: s, rimPrimary: p, rimSecondary: r)
    }
}
