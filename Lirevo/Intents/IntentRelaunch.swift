// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import os

/// Kestirmeler'in arka planda başlattığı süreçten normal açılmış bir sürece geçiş (M7-T6).
///
/// Arka planda başlatılan süreç (`activationPolicy == .prohibited` ile açılır) olay ve ekran saati almaz, eylemden
/// 30 sn sonra da sistem tarafından kapatılır; `setActivationPolicy` ve `openAppWhenRun` bunu düzeltmedi. Bu yüzden
/// eylem uygulandıktan sonra uygulama kendini NSWorkspace ile yeni bir örnek olarak açar ve bu örnek kapanır. Yeni
/// örnek "dışarıdan açılmış" sayılır (Kestirmeler onu kapatmaz). Ayarlar zaten kaydedildiği için korunur; Sahne Modu
/// `stage.openOnLaunch` notuyla taşınır.
@MainActor
enum IntentRelaunch {
    static var launchedInBackground = false
    static let stageOnLaunchKey = "stage.openOnLaunch"
    private static var scheduled = false
    /// Yeni örnek açılmadan önce: genel kısayolları bırak (yeni örnek kaydedebilsin).
    static var beforeRelaunch: @MainActor () -> Void = {}
    private static let logger = Log.logger(.app)

    /// Eylemden sonra çağrılır; yalnız arka plan açılışında bir kez yeniden başlatır.
    static func afterIntent() {
        guard launchedInBackground, !scheduled else { return }
        scheduled = true
        logger.notice("Kestirmeler arka plan açılışı: uygulama normal yoldan yeniden başlatılıyor")
        Task { @MainActor in
            // Eylemin yanıtı Kestirmeler'e ulaşsın.
            try? await Task.sleep(for: .milliseconds(600))
            relaunch { scheduled = false }
        }
    }

    /// Uygulamayı yeni örnek olarak açar, bu örneği kapatır (Kestirmeler arka plan açılışı, dil değişimi).
    static func relaunch(onFailure: @escaping @MainActor () -> Void = {}) {
        beforeRelaunch()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    logger.error("Yeniden başlatılamadı: \(String(describing: error), privacy: .public)")
                    onFailure()
                    return
                }
                NSApp.terminate(nil)
            }
        }
    }
}
