// SPDX-License-Identifier: GPL-3.0-or-later

/// Bir alt sistemin kimliği. Sistem Durumu panelinde ve olaylarda kullanılır (docs/trd.md §3.2).
///
/// Yeni alt sistemler kendi modüllerinde `extension SubsystemID { static let … }` ile eklenebilir.
public struct SubsystemID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

public extension SubsystemID {
    static let spotify = SubsystemID("nowPlaying.spotify")
    static let music = SubsystemID("nowPlaying.music")
    static let systemAudio = SubsystemID("analysis.systemAudio")
    static let lyrics = SubsystemID("lyrics")
    static let palette = SubsystemID("palette")
    static let rimLight = SubsystemID("rendering.rimLight")
    static let lockScreen = SubsystemID("presentation.lockScreen")
    static let power = SubsystemID("platform.power")
    static let persistence = SubsystemID("persistence")
    static let updates = SubsystemID("services.updates")
    static let capabilities = SubsystemID("services.capabilities")
}

/// Bir alt sistemin sağlık durumu (docs/trd.md §3.2).
///
/// `reason` teşhis amaçlıdır: loglarda ve teşhis paketinde görünür, kullanıcıya olduğu gibi
/// **gösterilmez**. Sistem Durumu paneli kullanıcı metnini `SubsystemID` + durumdan,
/// `Localizable.xcstrings` üzerinden üretir. Bu yüzden `reason` kişisel veri (şarkı adı vb.) içermemeli.
public enum HealthState: Sendable, Equatable, Hashable {
    /// Beklendiği gibi çalışıyor.
    case ok
    /// Çalışıyor ama yedek davranışla veya kısıtlı (ör. AppleScript zaman aşımları, SyntheticPulse).
    case degraded(reason: String)
    /// Kullanılamıyor (ör. izin yok, Metal cihazı yok). Sahne motoru yedek davranışa geçer.
    case unavailable(reason: String)
    /// Kullanıcı veya feature flag tarafından kapatılmış.
    case disabled

    /// Alt sistem en azından kısıtlı biçimde iş görüyor mu?
    public var isOperational: Bool {
        switch self {
        case .ok, .degraded: true
        case .unavailable, .disabled: false
        }
    }

    /// Menü ikonunda uyarı gerektiriyor mu? (docs/app_flow.md §9: bir alt sistem `unavailable`.)
    public var needsAttention: Bool {
        if case .unavailable = self { return true }
        return false
    }

    /// Teşhis için kısa, sabit etiket.
    public var label: String {
        switch self {
        case .ok: "ok"
        case .degraded: "degraded"
        case .unavailable: "unavailable"
        case .disabled: "disabled"
        }
    }

    public var reason: String? {
        switch self {
        case .degraded(let reason), .unavailable(let reason): reason
        case .ok, .disabled: nil
        }
    }
}

/// Her servis bu protokolü uygular ve Sistem Durumu panelinde görünür (CLAUDE.md, docs/trd.md §3.2).
public protocol HealthReporting: Sendable {
    var id: SubsystemID { get }
    var health: HealthState { get async }
}

/// Bir alt sistemin sağlığı değiştiğinde yayınlanır. Herhangi bir servis yayınlayabilir
/// (docs/backend_schema.md §6 `healthChanged`). Tüketiciler: Sistem Durumu, menü ikonu.
public struct HealthChanged: BusEvent, Equatable {
    public let subsystem: SubsystemID
    public let state: HealthState

    public init(subsystem: SubsystemID, state: HealthState) {
        self.subsystem = subsystem
        self.state = state
    }
}
