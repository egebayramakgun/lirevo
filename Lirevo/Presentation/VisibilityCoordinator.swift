// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import NowPlaying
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
final class VisibilityCoordinator {
    static let modeKey = "visibility.mode"

    private(set) var policy = VisibilityPolicy()
    private let eventBus: EventBus
    private let defaults: UserDefaults
    private let idleDelay: Duration
    private let apply: @MainActor (VisibilityOutput) -> Void
    private var tasks: [Task<Void, Never>] = []
    private var idleTask: Task<Void, Never>?
    private let logger = Log.logger(.presentation)

    init(eventBus: EventBus, defaults: UserDefaults = .standard, idleDelay: Duration = .seconds(30), isLocked: Bool = false,
         apply: @escaping @MainActor (VisibilityOutput) -> Void) {
        self.eventBus = eventBus
        self.defaults = defaults
        self.idleDelay = idleDelay
        self.apply = apply
        policy.isLocked = isLocked
        policy.mode = Self.mode(in: defaults)
    }

    static func mode(in defaults: UserDefaults) -> VisibilityMode {
        defaults.string(forKey: modeKey).flatMap(VisibilityMode.init(rawValue:)) ?? .always
    }

    func start() {
        guard tasks.isEmpty else { return }
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let locks = eventBus.subscribe(to: LockStateChanged.self)
        let sleeps = eventBus.subscribe(to: ScreenSleepChanged.self)
        tasks = [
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
