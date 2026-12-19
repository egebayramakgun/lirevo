// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import IOKit.ps
import os

/// Güç koşulları: güç kaynağı, Düşük Güç Modu, termal durum (docs/trd.md §4.8 `PowerGovernor`).
public struct PowerConditions: Sendable, Equatable {
    public enum Source: String, Sendable { case ac, battery }

    public var source: Source
    public var lowPowerMode: Bool
    public var thermal: ProcessInfo.ThermalState
    /// Kullanıcı tercihi (M8-T1, Ayarlar > Gelişmiş > Performans): fişteyken 60 fps "Akıcı"; kapalıysa 30 fps "Verimli".
    /// Pilde, Düşük Güç Modu'nda ve ısınmada etkisiz.
    public var smooth: Bool

    /// `performance.smooth` (varsayılan kapalı: Verimli).
    public static let smoothKey = "performance.smooth"

    public init(source: Source, lowPowerMode: Bool, thermal: ProcessInfo.ThermalState, smooth: Bool = false) {
        self.source = source
        self.lowPowerMode = lowPowerMode
        self.thermal = thermal
        self.smooth = smooth
    }

    /// Sistemden anlık okuma. Güç kaynağı bilgisi alınamazsa (masaüstü Mac) fiş kabul edilir.
    public static func current() -> PowerConditions {
        var source = Source.ac
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?,
           type == kIOPMBatteryPowerKey {
            source = .battery
        }
        return PowerConditions(source: source, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                               thermal: ProcessInfo.processInfo.thermalState,
                               smooth: UserDefaults.standard.bool(forKey: smoothKey))
    }
}

/// Render bütçesi (docs/backend_schema.md §6 `powerBudgetChanged`). Öncelik: termal > Düşük Güç > pil > fiş.
public struct PowerBudget: BusEvent, Equatable {
    public enum Reason: String, Sendable {
        case ac, battery, lowPower, thermal
    }

    /// Işığın en yüksek kare hızı.
    public var maxFramesPerSecond: Int
    /// Nabız parıltıyı genişletmez (yalnız parlaklık).
    public var limitGlow: Bool
    /// Işık sabit moda geçer (sürekli çizim yok).
    public var staticRim: Bool
    public var reason: Reason

    public init(maxFramesPerSecond: Int, limitGlow: Bool, staticRim: Bool, reason: Reason) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.limitGlow = limitGlow
        self.staticRim = staticRim
        self.reason = reason
    }

    /// Fişte, "Akıcı".
    public static let ac = PowerBudget(maxFramesPerSecond: 60, limitGlow: false, staticRim: false, reason: .ac)
    /// Fişte, "Verimli" (varsayılan; M8-T1 ölçümü: 60 fps'e göre CPU ~%27 daha az).
    public static let acEfficient = PowerBudget(maxFramesPerSecond: 30, limitGlow: false, staticRim: false, reason: .ac)
    public static let battery = PowerBudget(maxFramesPerSecond: 30, limitGlow: false, staticRim: false, reason: .battery)
    public static let lowPower = PowerBudget(maxFramesPerSecond: 24, limitGlow: true, staticRim: false, reason: .lowPower)
    public static let thermal = PowerBudget(maxFramesPerSecond: 24, limitGlow: true, staticRim: true, reason: .thermal)

    public static func budget(for c: PowerConditions) -> PowerBudget {
        switch c.thermal {
        case .serious, .critical: return .thermal
        default: break
        }
        if c.lowPowerMode { return .lowPower }
        if c.source == .battery { return .battery }
        return c.smooth ? .ac : .acEfficient
    }
}

/// Güç koşullarını izler, bütçeyi `PowerBudget` olayıyla yayınlar ve Sistem Durumu'nda "Güç" satırını sağlar
/// (M4-T7). Termal kısıtlamada sağlık `degraded(thermal)`.
public actor PowerGovernor: HealthReporting {
    public enum HealthReason {
        public static let thermal = "thermal"
    }

    public nonisolated let id = SubsystemID.power
    public private(set) var budget: PowerBudget
    public private(set) var conditions: PowerConditions
    private let eventBus: EventBus
    private let read: @Sendable () -> PowerConditions
    private var observers: [any NSObjectProtocol] = []
    private var runLoopSource: CFRunLoopSource?
    private var callbackBox: CallbackBox?
    private let logger = Log.logger(.power)
    private let snapshot: OSAllocatedUnfairLock<PowerBudget>

    /// Son yayınlanan bütçe; eşzamanlı okuma (Sistem Durumu açıklaması).
    public nonisolated var currentBudget: PowerBudget { snapshot.withLock { $0 } }

    public init(eventBus: EventBus, read: @escaping @Sendable () -> PowerConditions = PowerConditions.current) {
        self.eventBus = eventBus
        self.read = read
        let initial = read()
        conditions = initial
        budget = PowerBudget.budget(for: initial)
        snapshot = OSAllocatedUnfairLock(initialState: PowerBudget.budget(for: initial))
    }

    public var health: HealthState {
        budget.reason == .thermal ? .degraded(reason: HealthReason.thermal) : .ok
    }

    /// İlk bütçeyi yayınlar ve değişimleri izlemeye başlar.
    public func start() {
        publish(force: true)
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { await self?.refresh() }
            })
        }
        // Güç kaynağı değişimi: IOKit bildirimi ana çalışma döngüsünde.
        // Kutu kaynakla birlikte yaşar (`passRetained`): kaynak durdurulmadan valinin silinmesi geri çağrıyı serbest
        // bırakılmış belleğe yönlendiriyordu (M7-T2 sırasında test sürecinde iki çökme, `PowerGovernor.start` closure #3).
        // `stop()` çağrılmazsa kutu ve kaynak kalır; geri çağrı zayıf referansla boşa döner, çökmez.
        let box = CallbackBox { [weak self] in Task { await self?.refresh() } }
        callbackBox = box
        let context = Unmanaged.passRetained(box).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue().callback()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        } else {
            Unmanaged.passUnretained(box).release()
        }
    }

    public func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        Self.teardown(runLoopSource, callbackBox)
        runLoopSource = nil
        callbackBox = nil
    }

    /// Kaynağı geçersiz kılar (bir daha tetiklenmez); kutunun kaynağa verilen sahipliğini ana kuyrukta bırakır, böylece
    /// o anda ana iş parçacığında süren bir geri çağrı kutuyu hâlâ geçerli bulur.
    private static func teardown(_ source: CFRunLoopSource?, _ box: CallbackBox?) {
        guard let source else { return }
        CFRunLoopSourceInvalidate(source)
        guard let box else { return }
        let retained = Unmanaged.passUnretained(box)
        DispatchQueue.main.async { retained.release() }
    }

    /// Koşulları yeniden okur; bütçe değiştiyse yayınlar.
    public func refresh() {
        conditions = read()
        publish(force: false)
    }

    private func publish(force: Bool) {
        let previous = budget
        budget = PowerBudget.budget(for: conditions)
        guard force || budget != previous else { return }
        let newBudget = budget
        snapshot.withLock { $0 = newBudget }
        logger.notice("Güç bütçesi: \(self.budget.reason.rawValue, privacy: .public), \(self.budget.maxFramesPerSecond, privacy: .public) fps, termal \(self.conditions.thermal.rawValue, privacy: .public)")
        eventBus.publish(budget)
        // Durum aynı kalsa da yayınlanır: Sistem Durumu satır açıklamasını (kaynak, fps) yenilesin.
        eventBus.publish(HealthChanged(subsystem: id, state: health))
    }
}

/// IOKit C geri çağrısı için kapanış taşıyıcı.
private final class CallbackBox: @unchecked Sendable {
    let callback: @Sendable () -> Void
    init(_ callback: @escaping @Sendable () -> Void) { self.callback = callback }
}
