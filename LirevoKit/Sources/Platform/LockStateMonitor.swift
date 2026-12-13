// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core

/// Ekran kilitlendi / kilit açıldı (docs/backend_schema.md §6 `lockStateChanged`).
public struct LockStateChanged: BusEvent, Equatable {
    public let isLocked: Bool
    public init(isLocked: Bool) { self.isLocked = isLocked }
}

/// Kilit durumu (docs/trd.md §4.8, M6-T4): `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` dağıtık
/// bildirimleri; başlangıç durumu `CGSessionCopyCurrentDictionary()` → `CGSSessionScreenIsLocked`. Private API değil.
@MainActor
public final class LockStateMonitor {
    public private(set) var isLocked: Bool
    private let eventBus: EventBus
    private var observers: [any NSObjectProtocol] = []
    private let logger = Log.logger(.platform)

    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")

    public init(eventBus: EventBus, initiallyLocked: Bool = LockStateMonitor.currentlyLocked()) {
        self.eventBus = eventBus
        isLocked = initiallyLocked
    }

    /// Oturum sözlüğündeki kilit bayrağı (oturum yoksa kilitli değil sayılır).
    public static func currentlyLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Gözlemciler bir kez eklenir; tekrar çağrı zararsız.
    public func start() {
        guard observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for (name, locked) in [(Self.lockedName, true), (Self.unlockedName, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(locked) }
            })
        }
    }

    public func stop() {
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers = []
    }

    /// Gözlemci sayısı (sızıntı testi).
    public var observerCount: Int { observers.count }

    /// Bildirimden ya da testten durum değişimi; aynı durum tekrar yayınlanmaz.
    public func set(_ locked: Bool) {
        guard locked != isLocked else { return }
        isLocked = locked
        logger.notice("Ekran \(locked ? "kilitlendi" : "kilidi açıldı", privacy: .public)")
        eventBus.publish(LockStateChanged(isLocked: locked))
    }
}
