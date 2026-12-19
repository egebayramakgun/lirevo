// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Uzaktan kapatılabilen özellikler (docs/trd.md §3.3, docs/backend_schema.md §8.2).
///
/// Ham değerler `capabilities.json` içindeki `features` anahtarlarıyla birebir aynıdır.
public enum FeatureFlag: String, CaseIterable, Sendable, Codable {
    case lockScreenBridge
    case lrclibProvider
    case translation
    case clipExport
    case symbolMapperML
}

/// Etkin özellik bayrakları.
///
/// Kural: Yerel varsayılanlar (`FeatureFlags.default`) başlangıç noktasıdır. Uzak
/// `capabilities.json` yalnızca **kapatabilir**, asla açamaz. Uzak dosya alınamaz, bozuksa veya
/// desteklenmeyen bir şema sürümündeyse yerel varsayılanlar geçerli kalır (fail-safe).
///
/// Bu bayraklar "özellik bu sürümde kullanılabilir mi" sorusunu yanıtlar; kullanıcı tercihleri
/// (ör. `experimental.lockScreen`) ayrıca UserDefaults'ta tutulur ve ikisi birlikte gerekir.
public struct FeatureFlags: Sendable, Equatable {
    private var enabled: Set<FeatureFlag>

    public init(enabled: Set<FeatureFlag>) {
        self.enabled = enabled
    }

    /// Yerel varsayılanlar. Henüz uygulanmamış özellikler kapalı başlar
    /// (docs/implementation_plan.md §0: yarım özellik feature flag arkasında);
    /// ilgili görev tamamlandığında burada açılır.
    public static let `default` = FeatureFlags(enabled: [
        .lrclibProvider,   // M5-T5
        .symbolMapperML,   // M5-T13
        .lockScreenBridge, // M9 (deneysel; kullanıcı ayrıca açar, build allowlist'i ve öz-test gerekir)
        // .translation      → M10-T1 (macOS 15+)
        // .clipExport       → M10-T3/T4
    ])

    public func isEnabled(_ flag: FeatureFlag) -> Bool {
        enabled.contains(flag)
    }

    public subscript(flag: FeatureFlag) -> Bool {
        isEnabled(flag)
    }

    /// Uzak yetenek dosyasını uygular. Yalnızca kapatma yönünde etkilidir.
    /// - Parameters:
    ///   - osBuild: Çalışan macOS build numarası (ör. `25B78`), `blockedOSBuilds` için.
    ///   - appVersion: Uygulama sürümü (ör. `1.0.0`), `blockedAppVersions` için.
    public func applying(_ remote: RemoteCapabilities, osBuild: String, appVersion: String) -> FeatureFlags {
        guard remote.schema <= RemoteCapabilities.supportedSchema else { return self }
        var result = self
        for (name, rule) in remote.features {
            guard let flag = FeatureFlag(rawValue: name) else { continue } // bilinmeyen özellik: yok say
            if !rule.isAllowed(osBuild: osBuild, appVersion: appVersion) {
                result.enabled.remove(flag)
            }
        }
        return result
    }

    /// Ham `capabilities.json` verisinden çözümler. Veri yoksa veya geçersizse `self` döner.
    /// İmza doğrulaması bu fonksiyonun **dışında**, çağırandan önce yapılmalıdır (M8-T3).
    public func applying(remoteData data: Data?, osBuild: String, appVersion: String) -> FeatureFlags {
        guard let data, let remote = try? RemoteCapabilities.decode(from: data) else { return self }
        return applying(remote, osBuild: osBuild, appVersion: appVersion)
    }
}
