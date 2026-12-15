// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import ServiceManagement

/// Girişte başlat (M7-T9, backend_schema §3 `launchAtLogin`): `SMAppService.mainApp`. Durumun tek kaynağı sistemdir
/// (kullanıcı Sistem Ayarları > Giriş Öğeleri'nden de kapatabilir); ayrı bir tercih tutulmaz.
@MainActor
protocol LoginItemControlling: AnyObject {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

enum LoginItemStatus: Equatable {
    case enabled
    /// Kayıtlı ama kullanıcı Sistem Ayarları'nda onaylamalı.
    case requiresApproval
    case disabled
    /// Giriş öğesi servisi yok (testler, servis kurulmadan).
    case unavailable
}

@MainActor
final class SystemLoginItem: LoginItemControlling {
    private let logger = Log.logger(.app)

    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        // `.notFound` henüz hiç kaydedilmemiş uygulama için de döner ("record not found"); kayıt denenebilir (M7-T9 elle
        // test bulgusu: önceden anahtar kilitleniyordu). Kayıt gerçekten olmazsa `register()` hata verir.
        case .notRegistered, .notFound: .disabled
        @unknown default: .disabled
        }
    }

    func register() throws {
        try SMAppService.mainApp.register()
        logger.notice("Girişte başlat: açık (\(String(describing: SMAppService.mainApp.status), privacy: .public))")
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
        logger.notice("Girişte başlat: kapalı")
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
