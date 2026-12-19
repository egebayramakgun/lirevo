// SPDX-License-Identifier: GPL-3.0-or-later

import Core

/// M9-T1: kilit ekranının üstünde çizilen özel alan (docs/trd.md §4.7 `LockScreenHost`, docs/spikes/S5.md).
///
/// Private çağrılar `SkyLightAPI`'de; bu tip yalnız onları güvenli kullanır: semboller eksikse `unsupported`, alan
/// oluşturulamazsa hata, alan bir kez kaldırılır. Etkinleştirme kararı (allowlist, `capabilities.json`, kullanıcı
/// tercihi, öz-test) burada değil, M9-T2/T3'te.
@MainActor
public final class LockScreenBridge {
    /// Alanın mutlak seviyesi: S5'te kilit ekranının üstünde görünen değer.
    public static let spaceLevel: Int32 = 400

    public enum Support: Equatable, Sendable {
        case available
        /// Framework ya da semboller yok (adlarıyla).
        case unsupported(missing: [String])
    }

    public enum BridgeError: Error, Equatable {
        case unsupported(missing: [String])
        /// `SLSSpaceCreate` 0 döndürdü.
        case spaceCreationFailed
    }

    public let support: Support
    private let api: SkyLightAPI?

    /// Sistem SkyLight'ı ile.
    public convenience init() {
        self.init(load: SkyLightAPI.load())
    }

    init(load: SkyLightAPI.LoadResult) {
        switch load {
        case let .loaded(api):
            self.api = api
            support = .available
        case let .missing(names):
            api = nil
            support = .unsupported(missing: names)
            Log.logger(.lockScreen).error("Kilit ekranı köprüsü desteklenmiyor; eksik: \(names.joined(separator: ", "), privacy: .public)")
        }
    }

    /// Sistem Durumu için: desteklenmiyorsa kullanılamaz; destekleniyorsa etkinleştirilene kadar kapalı.
    public var health: HealthState {
        switch support {
        case .available: .disabled
        case let .unsupported(missing): .unavailable(reason: "SkyLight sembolleri eksik: \(missing.joined(separator: ", "))")
        }
    }

    /// Kilit ekranının üstünde, seviyesi `spaceLevel` olan yeni bir alan oluşturup gösterir.
    public func makeSpace() throws -> LockScreenSpace {
        guard let api else {
            if case let .unsupported(missing) = support { throw BridgeError.unsupported(missing: missing) }
            throw BridgeError.unsupported(missing: [])
        }
        let connection = api.mainConnection()
        let id = api.spaceCreate(connection)
        guard id != 0 else {
            Log.logger(.lockScreen).error("Kilit ekranı alanı oluşturulamadı (kimlik 0)")
            throw BridgeError.spaceCreationFailed
        }
        api.spaceSetAbsoluteLevel(connection, id, Self.spaceLevel)
        api.showSpaces(connection, [id])
        Log.logger(.lockScreen).info("Kilit ekranı alanı oluşturuldu: \(id, privacy: .public)")
        return LockScreenSpace(api: api, connection: connection, id: id)
    }
}

/// Kilit ekranı alanı. Pencereler eklenir; `destroy()` alanı gizleyip kaldırır (bir kez; sonrası etkisiz).
@MainActor
public final class LockScreenSpace {
    public let id: UInt64
    private let api: SkyLightAPI
    private let connection: Int32
    public private(set) var isDestroyed = false
    public private(set) var isVisible = true

    init(api: SkyLightAPI, connection: Int32, id: UInt64) {
        self.api = api
        self.connection = connection
        self.id = id
    }

    /// Pencereleri (`NSWindow.windowNumber`) bu alana taşır; diğer alanlardan çıkarılırlar.
    public func add(windowNumbers: [Int]) {
        guard !isDestroyed, !windowNumbers.isEmpty else { return }
        api.addWindows(connection, id, windowNumbers)
    }

    public func show() {
        guard !isDestroyed, !isVisible else { return }
        api.showSpaces(connection, [id])
        isVisible = true
    }

    public func hide() {
        guard !isDestroyed, isVisible else { return }
        api.hideSpaces(connection, [id])
        isVisible = false
    }

    public func destroy() {
        guard !isDestroyed else { return }
        hide()
        api.spaceDestroy(connection, id)
        isDestroyed = true
        Log.logger(.lockScreen).info("Kilit ekranı alanı kaldırıldı: \(self.id, privacy: .public)")
    }
}

/// Modül grafiği testi için ad (diğer modüllerle aynı kalıp).
public enum LockScreenBridgeModule {
    public static let name = "LockScreenBridge"
}
