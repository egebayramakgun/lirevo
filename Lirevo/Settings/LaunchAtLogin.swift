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
    /// Uygulama bulunamadı (ör. DerivedData'dan taşındı).
    case unavailable
}

@MainActor
final class SystemLoginItem: LoginItemControlling {
    private let logger = Log.logger(.app)

    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .disabled
        case .notFound: .unavailable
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
