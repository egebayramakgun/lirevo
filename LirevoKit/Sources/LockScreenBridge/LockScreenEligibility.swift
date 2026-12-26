// SPDX-License-Identifier: GPL-3.0-or-later

import Core

/// M9-T2: kilit ekranı katmanı bu Mac'te açılabilir mi (docs/app_flow.md §7, docs/trd.md §4.7 kural 2).
///
/// Sıra akıştaki gibi: OS build doğrulanmış mı → `capabilities.json` kapatmış mı → semboller çözüldü mü → bu build'de
/// öz-test daha önce başarısız oldu mu. İlk engel döner; kullanıcı tercihi (`experimental.lockScreen`) ayrıca gerekir.
public enum LockScreenEligibility {
    /// Kilit ekranında görünürlüğü elle doğrulanmış macOS build'leri (alan ataması programla doğrulanamıyor,
    /// docs/spikes/S5.md). Yeni build: S5 deneyi ya da M9 elle kontrol listesi geçince eklenir.
    public static let verifiedBuilds: Set<String> = [
        "26B131",   // macOS 27.2.1, S5 Test A (2026-11-17)
        "26C62",    // macOS 27.3, S5 yeniden (2026-12-19, docs/manual_tests/M9.md)
        "26C91",    // macOS 27.3.1, S5 yeniden (2026-12-26, docs/manual_tests/M9.md)
    ]

    /// Bu build için daha önce kaydedilmiş öz-test sonucu (`lockscreen_probe`).
    public enum Probe: Equatable, Sendable {
        case ok
        case failed(detail: String?)
        case disabledRemote
    }

    public enum Verdict: Equatable, Sendable {
        case eligible
        /// Build allowlist'te değil.
        case osNotVerified(build: String)
        /// `capabilities.json` bu özelliği (ya da bu build'i / sürümü) kapattı; yerel bayrak kapalıysa da.
        case disabledRemotely
        case unsupported(missing: [String])
        /// Bu build'de öz-test başarısız oldu: kalıcı devre dışı (app_flow §7).
        case probeFailed(detail: String?)

        public var isEligible: Bool { self == .eligible }
    }

    /// - `featureEnabled`: uzak dosya uygulanmış `FeatureFlags[.lockScreenBridge]`.
    public static func evaluate(osBuild: String, featureEnabled: Bool, support: LockScreenBridge.Support,
                                previousProbe: Probe?, verified: Set<String> = verifiedBuilds) -> Verdict {
        guard verified.contains(osBuild) else { return .osNotVerified(build: osBuild) }
        guard featureEnabled else { return .disabledRemotely }
        if case let .unsupported(missing) = support { return .unsupported(missing: missing) }
        if case let .failed(detail) = previousProbe { return .probeFailed(detail: detail) }
        return .eligible
    }
}
