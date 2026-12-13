// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import NowPlaying
import Observation
import os
import Platform
import Presentation

/// `VisibilityPolicy`'yi olaylarla besler ve sonucu hedeflere uygular (M6-T5, docs/app_flow.md §6).
///
/// - Girdiler: çalma (duraklatmadan `idleDelay` sonra boşta), kilit, ekran uykusu, `visibility.mode`.
///   Ön plan kuralları ve panik gizle M6-T6'da, Sahne Modu M6-T7'de, kilit ekranı katmanı M9'da eklenir.
/// - Çıktılar: ışık ve sözlerin izni (`allowed`). Kart M7'de. Ekranı uyanık tutma `DisplayAwake`'in kendi kuralıyla
///   aynı sonucu verir. Ses analizi çalarken açık kalır.
@MainActor
@Observable
final class VisibilityCoordinator {
    static let modeKey = "visibility.mode"

    private(set) var policy = VisibilityPolicy()
    /// Otomatik gizleme nedeni (log ve menü); gizlenmiyorsa `nil`.
    private(set) var autoHideReason: String?
    @ObservationIgnored private let ownBundleID = Bundle.main.bundleIdentifier
    /// Saniyede bir ayar okunurken (kart ayarları vb.; M7-T3'e kadar).
    @ObservationIgnored var onPrefsTick: (@MainActor () -> Void)?
    /// Panik açıldı (Sahne Modu kapanır).
    @ObservationIgnored var onPanic: (@MainActor () -> Void)?
    @ObservationIgnored private let eventBus: EventBus
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let idleDelay: Duration
    @ObservationIgnored private let apply: @MainActor (VisibilityOutput) -> Void
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var foreground = ForegroundAppChanged(bundleID: nil, isFullscreen: false)
    @ObservationIgnored private let logger = Log.logger(.presentation)

    init(eventBus: EventBus, defaults: UserDefaults = .standard, idleDelay: Duration = .seconds(30), isLocked: Bool = false,
         apply: @escaping @MainActor (VisibilityOutput) -> Void) {
        self.eventBus = eventBus
        self.defaults = defaults
        self.idleDelay = idleDelay
        self.apply = apply
        policy.isLocked = isLocked
        policy.mode = Self.mode(in: defaults)
        policy.card = CardSettings(defaults: defaults).show
    }

    static func mode(in defaults: UserDefaults) -> VisibilityMode {
        defaults.string(forKey: modeKey).flatMap(VisibilityMode.init(rawValue:)) ?? .always
    }

    func start() {
        guard tasks.isEmpty else { return }
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let locks = eventBus.subscribe(to: LockStateChanged.self)
        let sleeps = eventBus.subscribe(to: ScreenSleepChanged.self)
        let apps = eventBus.subscribe(to: ForegroundAppChanged.self)
        tasks = [
            Task { [weak self] in for await e in apps { self?.foregroundChanged(e) } },
            Task { [weak self] in for await e in playback { self?.setPlaying(e.sample.state == .playing) } },
            Task { [weak self] in for await e in locks { self?.update { $0.isLocked = e.isLocked } } },
            Task { [weak self] in for await e in sleeps { self?.update { $0.screensAsleep = e.isAsleep } } },
            // Ayar arayüzü (M7) gelene kadar mod `defaults write` ile; saniyede bir okunur.
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    let mode = Self.mode(in: self.defaults)
                    if mode != self.policy.mode { self.update { $0.mode = mode } }
                    self.evaluateAutoHide()                           // `autoHide.*` ayarları da değişebilir
                    let card = CardSettings(defaults: self.defaults).show
                    if card != self.policy.card { self.update { $0.card = card } }
                    self.onPrefsTick?()
                }
            },
        ]
        publish(force: true)
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        idleTask?.cancel()
    }

    func setPlaying(_ playing: Bool) {
        idleTask?.cancel()
        idleTask = nil
        if playing {
            update { $0.isPlaying = true; $0.isIdle = false }
        } else {
            update { $0.isPlaying = false }
            let delay = idleDelay
            idleTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.update { $0.isIdle = true }
            }
        }
    }

    /// Ön plan uygulaması değişti: otomatik gizleme kuralları (M6-T6).
    func foregroundChanged(_ event: ForegroundAppChanged) {
        foreground = event
        evaluateAutoHide()
    }

    private func evaluateAutoHide() {
        let reason = AutoHideRules(defaults: defaults).reason(bundleID: foreground.bundleID, isFullscreen: foreground.isFullscreen,
                                                               ownBundleID: ownBundleID)
        guard reason != autoHideReason else { return }
        autoHideReason = reason
        logger.notice("Otomatik gizleme: \(reason ?? "kapalı", privacy: .public) (\(self.foreground.bundleID ?? "-", privacy: .public))")
        update { $0.autoHidden = reason != nil }
    }

    @ObservationIgnored private var previewTask: Task<Void, Never>?

    /// Ayarlardaki Önizle: `seconds` boyunca masaüstünde göster.
    func preview(seconds: Double = 5) {
        previewTask?.cancel()
        update { $0.previewing = true }
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.update { $0.previewing = false }
        }
    }

    /// Panik gizle (⌃⌥⌘H): her şeyi hemen gizler; tekrar çağrılınca geri açar.
    func togglePanic() {
        let hidden = !policy.panicHidden
        logger.notice("Panik gizle: \(hidden ? "açık" : "kapalı", privacy: .public)")
        if hidden { onPanic?() }
        update { $0.panicHidden = hidden }
    }

    func update(_ change: (inout VisibilityPolicy) -> Void) {
        let before = policy
        change(&policy)
        guard policy != before else { return }
        if policy.state != before.state {
            logger.notice("Görünürlük: \(before.state.rawValue, privacy: .public) → \(self.policy.state.rawValue, privacy: .public)")
        }
        publish(force: policy.output != before.output)
    }

    private func publish(force: Bool) {
        guard force else { return }
        apply(policy.output)
    }
}
