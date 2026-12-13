// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import IOKit.pwr_mgt

/// Ekranın boşta uyumasını engelleyen güç iddiası. Testlerde sahte uygulama verilir.
@MainActor
public protocol DisplaySleepAssertion: AnyObject {
    /// İddiayı alır; başarılıysa `true`.
    func acquire(reason: String) -> Bool
    func release()
}

/// `IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep)`.
@MainActor
public final class IOKitDisplaySleepAssertion: DisplaySleepAssertion {
    private var id: IOPMAssertionID = 0
    private var held = false

    public init() {}

    public func acquire(reason: String) -> Bool {
        guard !held else { return true }
        let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        held = result == kIOReturnSuccess
        return held
    }

    public func release() {
        guard held else { return }
        IOPMAssertionRelease(id)
        held = false
        id = 0
    }

    /// Bu sürecin tuttuğu "ekran uyumasın" iddialarının sayısı (sızıntı testi).
    public static func processAssertionCount() -> Int {
        var byProcess: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
              let dict = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return 0 }
        let pid = NSNumber(value: ProcessInfo.processInfo.processIdentifier)
        return (dict[pid] ?? []).filter {
            ($0[kIOPMAssertionTypeKey] as? String) == kIOPMAssertPreventUserIdleDisplaySleep
        }.count
    }
}

/// Ekranı uyanık tutma kuralı (docs/app_flow.md §6, M6-T4): `display.keepAwake` açıksa iddia yalnız
/// *müzik çalıyor* ∧ *en az bir sunum hedefi görünür* ∧ *kilitli değil* ∧ *ekran uyanık* iken tutulur.
/// Duraklatınca `releaseDelay` (30 sn) sonra, hedef kalmayınca, kilitlenince ya da ekran uyuyunca hemen bırakılır.
@MainActor
public final class DisplayAwake {
    public static let enabledKey = "display.keepAwake"

    public private(set) var isHolding = false
    public var enabled: Bool { didSet { evaluate() } }
    private var playing = false
    private var targetsVisible = false
    private var locked = false
    private var asleep = false
    private let assertion: any DisplaySleepAssertion
    private let releaseDelay: Duration
    private var releaseTask: Task<Void, Never>?
    private let reason: String
    private let logger = Log.logger(.power)

    public init(assertion: any DisplaySleepAssertion = IOKitDisplaySleepAssertion(), enabled: Bool = true,
                releaseDelay: Duration = .seconds(30), reason: String = "Lyrics on screen") {
        self.assertion = assertion
        self.enabled = enabled
        self.releaseDelay = releaseDelay
        self.reason = reason
    }

    public func setPlaying(_ value: Bool) { playing = value; evaluate() }
    public func setTargetsVisible(_ value: Bool) { targetsVisible = value; evaluate() }
    public func setLocked(_ value: Bool) { locked = value; evaluate() }
    public func setScreensAsleep(_ value: Bool) { asleep = value; evaluate() }

    /// Uygulama kapanırken.
    public func stop() {
        releaseTask?.cancel()
        releaseTask = nil
        release()
    }

    private func evaluate() {
        let blocked = !enabled || !targetsVisible || locked || asleep
        if blocked {
            releaseTask?.cancel()
            releaseTask = nil
            release()
        } else if playing {
            releaseTask?.cancel()
            releaseTask = nil
            hold()
        } else if isHolding, releaseTask == nil {
            // Duraklatıldı: hedefler hâlâ görünür; 30 sn sonra bırak (hedefler de o sırada gizlenir).
            let delay = releaseDelay
            releaseTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.releaseTask = nil
                self?.release()
            }
        }
    }

    private func hold() {
        guard !isHolding else { return }
        isHolding = assertion.acquire(reason: reason)
        if isHolding { logger.notice("Ekran uyanık tutuluyor") } else { logger.error("Ekran uyanık tutma iddiası alınamadı") }
    }

    private func release() {
        guard isHolding else { return }
        assertion.release()
        isHolding = false
        logger.notice("Ekran uyanık tutma bırakıldı")
    }
}
