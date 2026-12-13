// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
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
