// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core

/// Ekranlar uyudu / uyandı (docs/backend_schema.md §6 `screenSleepChanged`).
public struct ScreenSleepChanged: BusEvent, Equatable {
    public let isAsleep: Bool
    public init(isAsleep: Bool) { self.isAsleep = isAsleep }
}

/// `NSWorkspace.screensDidSleep/WakeNotification` → `ScreenSleepChanged` (docs/trd.md §4.8 "Ekran uyku", M4-T7).
@MainActor
public final class ScreenSleepMonitor {
    public private(set) var isAsleep = false
    private let eventBus: EventBus
    private var observers: [any NSObjectProtocol] = []
    private let logger = Log.logger(.platform)

    public init(eventBus: EventBus) { self.eventBus = eventBus }

    public func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(asleep) }
            })
        }
    }

    public func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    /// Bildirimden ya da testten durum değişimi.
    public func set(_ asleep: Bool) {
        guard asleep != isAsleep else { return }
        isAsleep = asleep
        logger.notice("Ekran \(asleep ? "uyudu" : "uyandı", privacy: .public)")
        eventBus.publish(ScreenSleepChanged(isAsleep: asleep))
    }
}
