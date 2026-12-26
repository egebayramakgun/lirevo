// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import LockScreenBridge
import Observation
import os
import Persistence
import Presentation

/// Köprünün etkinleştirme akışına gereken kısmı (testlerde sahtesi verilir).
@MainActor
protocol LockScreenBridging: AnyObject {
    var support: LockScreenBridge.Support { get }
    func openSpace() throws -> any LockScreenSpacing
}

@MainActor
protocol LockScreenSpacing: AnyObject {
    var id: UInt64 { get }
    func add(windowNumbers: [Int])
    func destroy()
}

extension LockScreenBridge: LockScreenBridging {
    func openSpace() throws -> any LockScreenSpacing { try makeSpace() }
}

extension LockScreenSpace: LockScreenSpacing {}

/// Öz-test kayıtları (`lockscreen_probe`).
nonisolated protocol LockScreenProbeRecording: Sendable {
    func lockScreenProbe(osBuild: String) async throws -> LockScreenProbeRecord?
    func storeLockScreenProbe(_ record: LockScreenProbeRecord) async throws
    func clearLockScreenProbe(osBuild: String) async throws
}

nonisolated extension AppDatabase: LockScreenProbeRecording {}

/// M9-T3: kilit ekranı katmanının etkinleştirme akışı (docs/app_flow.md §7, docs/trd.md §4.7 kural 4).
///
/// - `enable()`: uygunluk (allowlist → uzak kapatma → semboller → önceki öz-test) → öz-test: alan oluşturulur (kimlik
///   ≠ 0), küçük görünmez bir test penceresi alana taşınır, alan kaldırılır. Başarılıysa tercih açılır ve build için
///   `ok` yazılır; başarısızsa build için `failed` yazılır (kalıcı devre dışı), tercih kapalı kalır.
/// - Alan ataması programla doğrulanamaz (S5): görünürlüğü build allowlist'i güvenceler.
/// - `refresh()`: açılışta tercih açıksa uygunluk yeniden değerlendirilir (ör. macOS güncellendi).
/// - Ayarlar arayüzü M9-T5'te; bayrak (`FeatureFlag.lockScreenBridge`) o zamana kadar kapalı.
@MainActor
@Observable
final class LockScreenActivation {
    static let preferenceKey = "experimental.lockScreen"
    /// Kilitliyken çökme sonrası öz-test kaydındaki neden (Ayarlar'da ayrı metin).
    static let crashDetail = "crashed while locked"

    /// Son kilitte katman açılamadı (alan oluşturulamadı); menüde tek seferlik uyarı (app_flow §7).
    var fallbackNotice = false

    enum State: Equatable {
        /// Kullanıcı açmadı.
        case off
        /// Açmak istendi ama bu Mac'te olmuyor (neden).
        case unavailable(LockScreenEligibility.Verdict)
        case testing
        case enabled
        /// Öz-test bu build'de başarısız oldu (kalıcı).
        case failed(detail: String)
    }

    private(set) var state: State = .off {
        didSet { if state != oldValue { onChange?(state) } }
    }
    @ObservationIgnored var onChange: ((State) -> Void)?

    @ObservationIgnored private let bridge: any LockScreenBridging
    @ObservationIgnored private let probes: any LockScreenProbeRecording
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let osBuild: String
    @ObservationIgnored private let featureEnabled: () -> Bool
    @ObservationIgnored private let verified: Set<String>
    /// Öz-test penceresi; testlerde sahte numara verilir.
    @ObservationIgnored private let makeTestWindow: @MainActor () -> (number: Int, close: () -> Void)?

    init(bridge: any LockScreenBridging, probes: any LockScreenProbeRecording, defaults: UserDefaults = .standard,
         osBuild: String = SystemInfo.osBuild, featureEnabled: @escaping () -> Bool = { FeatureFlags.default[.lockScreenBridge] },
         verified: Set<String> = LockScreenEligibility.verifiedBuilds,
         makeTestWindow: @escaping @MainActor () -> (number: Int, close: () -> Void)? = LockScreenActivation.testWindow) {
        self.bridge = bridge
        self.probes = probes
        self.defaults = defaults
        self.osBuild = osBuild
        self.featureEnabled = featureEnabled
        self.verified = verified
        self.makeTestWindow = makeTestWindow
        // Çökme koruması (docs/decisions/M9-T6-xpc.md): önceki çalıştırma kilitliyken bitmediyse işaret kalmıştır.
        // Host kurulmadan, eşzamanlı okunur (bu oturumun kilidiyle karışmasın).
        if let build = defaults.string(forKey: LockScreenHost.sessionMarkerKey) {
            crashedBuild = build
            defaults.removeObject(forKey: LockScreenHost.sessionMarkerKey)
        }
    }

    /// Önceki çalıştırma kilitliyken çöktüyse o build; `refresh()` kaydeder.
    @ObservationIgnored private var crashedBuild: String?

    var isPreferred: Bool { defaults.bool(forKey: Self.preferenceKey) }

    /// Bu Mac'te şu an uygun mu (kullanıcı tercihi hariç).
    func eligibility() async -> LockScreenEligibility.Verdict {
        let record = try? await probes.lockScreenProbe(osBuild: osBuild)
        let probe: LockScreenEligibility.Probe? = switch record?.result {
        case .ok: .ok
        case .failed: .failed(detail: record?.detail)
        case .disabledRemote: .disabledRemote
        case nil: nil
        }
        return LockScreenEligibility.evaluate(osBuild: osBuild, featureEnabled: featureEnabled(), support: bridge.support,
                                              previousProbe: probe, verified: verified)
    }

    /// Açılışta: tercih açıksa koşullar hâlâ sağlanıyor mu.
    func refresh() async {
        if let build = crashedBuild {
            crashedBuild = nil
            try? await probes.storeLockScreenProbe(LockScreenProbeRecord(osBuild: build, result: .failed, detail: Self.crashDetail))
            Log.logger(.lockScreen).error("Önceki çalıştırma kilitliyken bitti; katman bu build için kapatıldı (\(build, privacy: .public))")
        }
        guard isPreferred else { state = .off; return }
        let verdict = await eligibility()
        state = verdict.isEligible ? .enabled : .unavailable(verdict)
    }

    /// Kullanıcı açtı: uygunluk, sonra öz-test. Sonuç durumu döner.
    @discardableResult
    func enable() async -> State {
        let verdict = await eligibility()
        guard verdict.isEligible else {
            // Başarısız öz-test ya da kilitte çökme kaydının üstüne yazılmaz: uzaktan geri açılınca o engel sürmeli.
            if verdict == .disabledRemotely, (try? await probes.lockScreenProbe(osBuild: osBuild))?.result != .failed {
                try? await probes.storeLockScreenProbe(LockScreenProbeRecord(osBuild: osBuild, result: .disabledRemote))
            }
            // Tercihe dokunulmaz: daha önce açıksa engel kalkınca katman kendiliğinden geri gelir.
            state = .unavailable(verdict)
            Log.logger(.lockScreen).info("Kilit ekranı açılamadı: \(String(describing: verdict), privacy: .public)")
            return state
        }
        state = .testing
        switch selfTest() {
        case .success:
            try? await probes.storeLockScreenProbe(LockScreenProbeRecord(osBuild: osBuild, result: .ok))
            defaults.set(true, forKey: Self.preferenceKey)
            state = .enabled
            Log.logger(.lockScreen).info("Kilit ekranı öz-testi geçti (\(self.osBuild, privacy: .public))")
        case let .failure(detail):
            try? await probes.storeLockScreenProbe(LockScreenProbeRecord(osBuild: osBuild, result: .failed, detail: detail))
            defaults.set(false, forKey: Self.preferenceKey)
            state = .failed(detail: detail)
            Log.logger(.lockScreen).error("Kilit ekranı öz-testi başarısız (\(self.osBuild, privacy: .public)): \(detail, privacy: .public)")
        }
        return state
    }

    /// Kapatır. "Kilit ekranı ve Sahne Modu" görünürlüğü seçiliyse "Yalnız Sahne Modu"na döner (kilit ekranı yokken
    /// aynı anlam; seçenek listeden kalkar).
    /// Bu build'in başarısız kaydını silip yeniden dener (Ayarlar > "Yeniden dene").
    @discardableResult
    func retry() async -> State {
        try? await probes.clearLockScreenProbe(osBuild: osBuild)
        return await enable()
    }

    func disable() {
        defaults.set(false, forKey: Self.preferenceKey)
        if VisibilityCoordinator.mode(in: defaults) == .lockedOnly {
            defaults.set(VisibilityMode.stageOnly.rawValue, forKey: VisibilityCoordinator.modeKey)
        }
        state = .off
    }

    private enum TestResult { case success, failure(String) }

    private func selfTest() -> TestResult {
        let space: any LockScreenSpacing
        do {
            space = try bridge.openSpace()
        } catch LockScreenBridge.BridgeError.spaceCreationFailed {
            return .failure("space id 0")
        } catch {
            return .failure("space: \(error)")
        }
        defer { space.destroy() }
        guard space.id != 0 else { return .failure("space id 0") }
        guard let window = makeTestWindow() else { return .failure("test window") }
        defer { window.close() }
        space.add(windowNumbers: [window.number])
        return .success
    }

    /// 1×1 pt, saydam, tıklanamaz test paneli.
    static func testWindow() -> (number: Int, close: () -> Void)? {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.orderFrontRegardless()
        guard panel.windowNumber > 0 else { panel.close(); return nil }
        return (panel.windowNumber, { panel.orderOut(nil); panel.close() })
    }

    /// Sistem Durumu karşılığı: tercih kapalıyken kapalı (açmayan kullanıcıda uyarı yok); açıkken çalışıyorsa tamam,
    /// olmuyorsa kullanılamıyor.
    var health: HealthState {
        switch state {
        case .off: .disabled
        case .enabled, .testing: .ok
        case let .unavailable(verdict): .unavailable(reason: "lock screen: \(verdict)")
        case let .failed(detail): .unavailable(reason: "lock screen self-test: \(detail)")
        }
    }
}

/// Sistem Durumu'nda kilit ekranı satırı (`SubsystemID.lockScreen`).
actor LockScreenHealthService: HealthReporting {
    nonisolated let id = SubsystemID.lockScreen
    private(set) var health: HealthState = .disabled
    private let eventBus: EventBus?

    init(eventBus: EventBus?) {
        self.eventBus = eventBus
    }

    func set(_ state: HealthState) {
        guard state != health else { return }
        health = state
        eventBus?.publish(HealthChanged(subsystem: id, state: state))
    }
}
