// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation
import LockScreenBridge
import Persistence
import Presentation
import Testing
@testable import Lirevo

/// M9-T3: kilit ekranı etkinleştirme akışı (docs/app_flow.md §7) — sahte köprü ve kayıtla.
@MainActor
struct LockScreenActivationTests {
    final class FakeSpace: LockScreenSpacing {
        let id: UInt64
        var added: [Int] = []
        var destroyed = false
        init(id: UInt64) { self.id = id }
        func add(windowNumbers: [Int]) { added += windowNumbers }
        func destroy() { destroyed = true }
    }

    final class FakeBridge: LockScreenBridging {
        var support: LockScreenBridge.Support = .available
        var error: LockScreenBridge.BridgeError?
        var spaces: [FakeSpace] = []
        func openSpace() throws -> any LockScreenSpacing {
            if let error { throw error }
            let space = FakeSpace(id: 9)
            spaces.append(space)
            return space
        }
    }

    actor FakeProbes: LockScreenProbeRecording {
        var records: [String: LockScreenProbeRecord] = [:]
        func lockScreenProbe(osBuild: String) async throws -> LockScreenProbeRecord? { records[osBuild] }
        func storeLockScreenProbe(_ record: LockScreenProbeRecord) async throws { records[record.osBuild] = record }
        func clearLockScreenProbe(osBuild: String) async throws { records[osBuild] = nil }
        func result(_ build: String) -> LockScreenProbeRecord.Result? { records[build]?.result }
    }

    var closed = 0

    func make(bridge: FakeBridge = FakeBridge(), probes: FakeProbes = FakeProbes(), defaults: UserDefaults = freshDefaults(),
              build: String = "B1", enabled: Bool = true, window: Bool = true) -> LockScreenActivation {
        LockScreenActivation(bridge: bridge, probes: probes, defaults: defaults, osBuild: build, featureEnabled: { enabled },
                             verified: ["B1"], makeTestWindow: { window ? (77, {}) : nil })
    }

    /// Başarılı öz-test: alan açılır, test penceresi taşınır, alan kaldırılır; tercih açık, build için `ok`.
    @Test func enableRunsSelfTest() async {
        let bridge = FakeBridge(), probes = FakeProbes(), defaults = freshDefaults()
        let activation = make(bridge: bridge, probes: probes, defaults: defaults)
        #expect(activation.state == .off && activation.health == .disabled)
        #expect(await activation.enable() == .enabled)
        #expect(bridge.spaces.count == 1 && bridge.spaces[0].added == [77] && bridge.spaces[0].destroyed)
        #expect(defaults.bool(forKey: LockScreenActivation.preferenceKey))
        #expect(await probes.result("B1") == .ok)
        #expect(activation.health == .ok)
        activation.disable()
        #expect(activation.state == .off && !defaults.bool(forKey: LockScreenActivation.preferenceKey))
    }

    /// Alan oluşturulamazsa: build için kalıcı `failed`, tercih kapalı; sonraki deneme öz-test yapmadan reddedilir.
    @Test func failedSelfTestDisablesBuild() async {
        let bridge = FakeBridge(), probes = FakeProbes(), defaults = freshDefaults()
        bridge.error = .spaceCreationFailed
        let activation = make(bridge: bridge, probes: probes, defaults: defaults)
        #expect(await activation.enable() == .failed(detail: "space id 0"))
        #expect(await probes.result("B1") == .failed && !defaults.bool(forKey: LockScreenActivation.preferenceKey))
        #expect(activation.health.needsAttention)
        bridge.error = nil
        #expect(await activation.enable() == .unavailable(.probeFailed(detail: "space id 0")))
        #expect(bridge.spaces.isEmpty)
    }

    /// Test penceresi açılamazsa da başarısız; alan yine kaldırılır.
    @Test func missingTestWindowFails() async {
        let bridge = FakeBridge()
        #expect(await make(bridge: bridge, window: false).enable() == .failed(detail: "test window"))
        #expect(bridge.spaces.first?.destroyed == true)
    }

    /// Uygun değilse öz-test yapılmaz: doğrulanmamış build, uzaktan kapatma (kaydedilir), eksik semboller.
    @Test func ineligibleSkipsSelfTest() async {
        let bridge = FakeBridge(), probes = FakeProbes()
        #expect(await make(bridge: bridge, probes: probes, build: "B2").enable() == .unavailable(.osNotVerified(build: "B2")))
        #expect(await make(bridge: bridge, probes: probes, enabled: false).enable() == .unavailable(.disabledRemotely))
        #expect(await probes.result("B1") == .disabledRemote)
        bridge.support = .unsupported(missing: ["X"])
        #expect(await make(bridge: bridge, probes: probes).enable() == .unavailable(.unsupported(missing: ["X"])))
        #expect(bridge.spaces.isEmpty)
    }

    /// Uzaktan kapalıyken anahtara basmak önceki tercihi ve başarısız kaydı silmez (M8-T3 canlı deneme).
    @Test func remoteBlockKeepsPreferenceAndFailure() async throws {
        let defaults = freshDefaults(), probes = FakeProbes()
        defaults.set(true, forKey: LockScreenActivation.preferenceKey)
        #expect(await make(probes: probes, defaults: defaults, enabled: false).enable() == .unavailable(.disabledRemotely))
        let restored = make(probes: probes, defaults: defaults)
        await restored.refresh()
        #expect(restored.state == .enabled)

        try await probes.storeLockScreenProbe(LockScreenProbeRecord(osBuild: "B1", result: .failed, detail: "x"))
        await make(probes: probes, defaults: defaults, enabled: false).enable()
        #expect(await probes.result("B1") == .failed)

        // Hiç açılmamışsa açılmış sayılmaz.
        let fresh = freshDefaults()
        await make(defaults: fresh, enabled: false).enable()
        #expect(!fresh.bool(forKey: LockScreenActivation.preferenceKey))
    }

    /// Açılışta: tercih açıksa koşullar yeniden değerlendirilir (ör. macOS güncellendi); kapalıysa kapalı.
    @Test func refreshOnLaunch() async {
        let defaults = freshDefaults()
        let activation = make(defaults: defaults)
        await activation.refresh()
        #expect(activation.state == .off)
        defaults.set(true, forKey: LockScreenActivation.preferenceKey)
        await activation.refresh()
        #expect(activation.state == .enabled)
        let updated = make(defaults: defaults, build: "B9")
        await updated.refresh()
        #expect(updated.state == .unavailable(.osNotVerified(build: "B9")))
        #expect(defaults.bool(forKey: LockScreenActivation.preferenceKey))   // tercih korunur: build doğrulanınca geri gelir
    }

    /// Kapatınca "Kilit ekranı ve Sahne Modu" görünürlüğü "Yalnız Sahne Modu"na döner; başka seçim korunur.
    @Test func disableResetsLockOnlyVisibility() async {
        let defaults = freshDefaults()
        let activation = make(defaults: defaults)
        await activation.enable()
        defaults.set(VisibilityMode.lockedOnly.rawValue, forKey: VisibilityCoordinator.modeKey)
        activation.disable()
        #expect(VisibilityCoordinator.mode(in: defaults) == .stageOnly)
        defaults.set(VisibilityMode.always.rawValue, forKey: VisibilityCoordinator.modeKey)
        activation.disable()
        #expect(VisibilityCoordinator.mode(in: defaults) == .always)
    }

    /// ⌃⌘Q tanınır: sahne kapanır ama tuş sisteme geçer (Mac kilitlenir).
    @Test func lockShortcutKeepsStage() {
        #expect(StageController.isLockShortcut(keyCode: 12, modifiers: [.control, .command]))
        #expect(!StageController.isLockShortcut(keyCode: 12, modifiers: [.command]))
        #expect(!StageController.isLockShortcut(keyCode: 13, modifiers: [.control, .command]))
    }

    /// Çökme koruması: önceki çalıştırma kilitliyken bittiyse (işaret kaldıysa) o build kalıcı devre dışı; "Yeniden dene"
    /// kaydı silip öz-testi tekrarlar.
    @Test func crashWhileLockedDisablesBuild() async {
        let defaults = freshDefaults(), probes = FakeProbes()
        defaults.set(true, forKey: LockScreenActivation.preferenceKey)
        defaults.set("B1", forKey: LockScreenHost.sessionMarkerKey)
        let activation = make(probes: probes, defaults: defaults)
        #expect(defaults.string(forKey: LockScreenHost.sessionMarkerKey) == nil)   // eşzamanlı okunup silindi
        await activation.refresh()
        #expect(activation.state == .unavailable(.probeFailed(detail: LockScreenActivation.crashDetail)))
        #expect(await probes.result("B1") == .failed)
        #expect(await activation.retry() == .enabled)
        #expect(await probes.result("B1") == .ok)
    }

    /// Durum değişince bildirim (Sistem Durumu güncellenir).
    @Test func notifiesOnChange() async {
        let activation = make()
        var seen: [LockScreenActivation.State] = []
        activation.onChange = { seen.append($0) }
        await activation.enable()
        #expect(seen == [.testing, .enabled])
    }
}
