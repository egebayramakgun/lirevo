// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import os

/// Bir uygulamaya Apple Event gönderme (Otomasyon) izninin durumu.
public enum AutomationStatus: Sendable, Equatable {
    case granted
    /// Kullanıcı reddetti ya da Sistem Ayarları'nda kapattı.
    case denied
    /// Henüz sorulmadı: ilk Apple Event izin istemini açar.
    case notDetermined
    /// Hedef uygulama çalışmıyor; durum ancak çalışırken sorgulanabilir.
    case targetNotRunning
    case unknown(Int)
}

/// Otomasyon izni tespiti (docs/trd.md §4.1, docs/app_flow.md §2). İzin istemi yalnız kullanıcı eylemiyle
/// açılır; arka plan kontrolleri `askUserIfNeeded: false` ile yapılır ve istem açmaz.
public enum AutomationPermission {
    /// Sistem Ayarları > Gizlilik ve Güvenlik > Otomasyon.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    /// İzin durumunu sorgular (bloklayan çağrı).
    ///
    /// Hedef **süreç kimliğiyle** adreslenir: paket kimliğiyle adreslendiğinde çağrı bazı uygulamalarda
    /// (ölçüm: Spotify, macOS 27.2.1) hiç dönmüyor; süreç kimliğiyle ~90 ms'de dönüyor
    /// (docs/manual_tests/M2.md). Hedef çalışmıyorsa çağrı yapılmaz.
    ///
    /// - Important: `askUserIfNeeded: true` iken çağrı, kullanıcı istemi yanıtlayana kadar bloklar
    ///   (ölçülen 19,7 sn, docs/spikes/S2.md). Doğrudan çağırmak yerine `check` / `request` kullanın.
    public static func status(bundleIdentifier: String, askUserIfNeeded: Bool = false) -> AutomationStatus {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else {
            return .targetNotRunning
        }
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        guard let descriptor = target.aeDesc else { return .unknown(0) }
        let status = AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, askUserIfNeeded)
        return map(status)
    }

    /// İstem açmadan durumu sorgular; çağıranı bloklamaz. Sistem `timeout` içinde yanıt vermezse
    /// `.unknown(-1712)` döner (çağıran script göndermemelidir).
    public static func check(bundleIdentifier: String, timeout: TimeInterval = 2) async -> AutomationStatus {
        await runDetached(timeout: timeout) { status(bundleIdentifier: bundleIdentifier, askUserIfNeeded: false) }
    }

    /// Gerekirse izin istemini açar ve sonucu döndürür. Çağıranı bloklamaz; istem ayrı bir iş parçacığında,
    /// kullanıcı yanıtlayana kadar bekler (zaman aşımı yok).
    public static func request(bundleIdentifier: String) async -> AutomationStatus {
        await runDetached(timeout: nil) { status(bundleIdentifier: bundleIdentifier, askUserIfNeeded: true) }
    }

    /// Bloklayan işi ayrı bir iş parçacığında çalıştırır; `timeout` verilirse süre dolunca `.unknown(-1712)` döner
    /// (iş arkada biter).
    static func runDetached(timeout: TimeInterval?, _ work: @escaping @Sendable () -> AutomationStatus) async -> AutomationStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<AutomationStatus, Never>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ status: AutomationStatus) {
                let first = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if first { continuation.resume(returning: status) }
            }
            let thread = Thread { finish(work()) }
            thread.name = "nowplaying.automation"
            thread.qualityOfService = .userInitiated
            thread.start()
            if let timeout {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) { finish(.unknown(-1712)) }
            }
        }
    }

    static func map(_ status: OSStatus) -> AutomationStatus {
        switch Int(status) {
        case 0: .granted
        case -1743: .denied                // errAEEventNotPermitted
        case -1744: .notDetermined         // errAEEventWouldRequireUserConsent
        case -600: .targetNotRunning       // procNotFound
        default: .unknown(Int(status))
        }
    }
}
