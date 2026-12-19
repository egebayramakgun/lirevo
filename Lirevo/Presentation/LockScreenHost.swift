// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import AppKit
import Foundation
import LockScreenBridge
import os

/// M9-T4: kilitliyken katmanları kilit ekranının üstüne taşır (docs/trd.md §4.7 `LockScreenHost`, docs/app_flow.md §7).
///
/// - Kilitlenince (katman etkinse) özel alan açılır ve Lirevo'nun pencereleri (ışık, sözler, kart, Sahne Modu) oraya
///   taşınır. Görünürlük kuralı aynı anda `lockVisible`'a geçip pencereleri gösterir; kilitliyken sonradan kurulan
///   pencereler `syncInterval`'da bir yakalanır.
/// - Kilit açılınca alan kaldırılır ve pencereler masaüstünde yeniden kurulur (`onUnlock`): kaldırılmış bir alandaki
///   pencerelerin davranışı belgelenmemiş, onlara güvenilmez.
/// - Alan açılamazsa o kilit oturumu için `lockFallback` (gizli) ve bir sonraki kilit açılışında tek seferlik bildirim
///   için `fallbackNoticeKey` işaretlenir (metin M9-T5).
@MainActor
final class LockScreenHost {
    static let fallbackNoticeKey = "lockScreen.fallbackNotice"
    /// Kilit oturumu sürüyor (değer: OS build). Kilit açılınca silinir; açılışta bulunursa uygulama kilitliyken çökmüştür
    /// (`LockScreenActivation`, docs/decisions/M9-T6-xpc.md).
    static let sessionMarkerKey = "lockScreen.inSession"
    static let syncInterval: Duration = .milliseconds(500)

    private let bridge: any LockScreenBridging
    private let defaults: UserDefaults
    private let osBuild: String
    /// Katman şu an etkin mi (`LockScreenActivation.state == .enabled`).
    var isEnabled: () -> Bool = { false }
    /// Taşınacak pencerelerin numaraları (`NSWindow.windowNumber`).
    var windowNumbers: () -> [Int] = { [] }
    /// Kilit oturumu başladı/bitti (ör. Sahne Modu kilitte kapanır).
    var onLockChange: ((_ onLockScreen: Bool) -> Void)?
    /// Kilit açıldıktan sonra pencereleri masaüstünde yeniden kurar.
    var onUnlock: (() -> Void)?
    /// Bu kilit oturumu katmansız sürüyor (alan açılamadı).
    var onFallback: (() -> Void)?

    private(set) var space: (any LockScreenSpacing)?
    private var added = Set<Int>()
    private var syncTask: Task<Void, Never>?
    private(set) var isLocked = false

    init(bridge: any LockScreenBridging, defaults: UserDefaults = .standard, osBuild: String = SystemInfo.osBuild) {
        self.bridge = bridge
        self.defaults = defaults
        self.osBuild = osBuild
        // Kilitliyken normal kapanış (ör. oturum kapatma) çökme sayılmasın.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            defaults.removeObject(forKey: Self.sessionMarkerKey)
        }
    }

    nonisolated(unsafe) private var terminationObserver: (any NSObjectProtocol)?

    func lockChanged(_ locked: Bool) {
        guard locked != isLocked else { return }
        isLocked = locked
        if locked { begin() } else { end() }
    }

    private func begin() {
        guard isEnabled() else { return }
        // Çökme koruması: private çağrılardan önce işaret; kilit açılınca silinir.
        defaults.set(osBuild, forKey: Self.sessionMarkerKey)
        do {
            space = try bridge.openSpace()
        } catch {
            defaults.removeObject(forKey: Self.sessionMarkerKey)
            Log.logger(.lockScreen).error("Kilit ekranı alanı açılamadı: \(String(describing: error), privacy: .public)")
            defaults.set(true, forKey: Self.fallbackNoticeKey)
            onFallback?()
            return
        }
        onLockChange?(true)
        sync()
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.syncInterval)
                self?.sync()
            }
        }
    }

    /// Henüz taşınmamış pencereleri alana ekler.
    func sync() {
        guard let space else { return }
        let fresh = windowNumbers().filter { $0 > 0 && !added.contains($0) }
        guard !fresh.isEmpty else { return }
        space.add(windowNumbers: fresh)
        added.formUnion(fresh)
    }

    private func end() {
        syncTask?.cancel()
        syncTask = nil
        guard let space else { return }
        space.destroy()
        defaults.removeObject(forKey: Self.sessionMarkerKey)
        self.space = nil
        added.removeAll()
        onLockChange?(false)
        onUnlock?()
        Log.logger(.lockScreen).info("Kilit açıldı: alan kaldırıldı, pencereler yeniden kuruldu")
    }

    /// Bekleyen tek seferlik bildirim varsa döndürür ve siler.
    func takeFallbackNotice() -> Bool {
        guard defaults.bool(forKey: Self.fallbackNoticeKey) else { return false }
        defaults.removeObject(forKey: Self.fallbackNoticeKey)
        return true
    }
}
