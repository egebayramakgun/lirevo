// SPDX-License-Identifier: GPL-3.0-or-later

import CoreFoundation
import Foundation

/// SkyLight'ın özel (private) API'si. **Uygulamadaki tüm private çağrılar yalnız bu dosyada** (CLAUDE.md teknik
/// kurallar, docs/trd.md §4.7 `LockScreenHost` kural 3).
///
/// - Bağlama yok: framework `dlopen`, semboller `dlsym` ile çalışma zamanında çözülür. Bir sembol eksikse yükleme
///   `missing` döner; hiçbir çağrı yapılmaz, çökme olmaz.
/// - Yöntem M0-S5'te doğrulandı (docs/spikes/S5.md): yüksek mutlak seviyeli özel bir alan (space) oluşturulur,
///   pencere oraya taşınır; alan kilit ekranının üstünde çizilir.
/// - Çağrılar `void` döndürdüğü için başarı programla doğrulanamaz (`SLSCopySpacesForWindows` çalışan durumda da boş
///   döner); bu yüzden o sembol kullanılmaz.
struct SkyLightAPI: @unchecked Sendable {
    typealias Connection = Int32
    typealias SpaceID = UInt64

    var mainConnection: () -> Connection
    var spaceCreate: (Connection) -> SpaceID
    var spaceSetAbsoluteLevel: (Connection, SpaceID, Int32) -> Void
    var showSpaces: (Connection, [SpaceID]) -> Void
    var hideSpaces: (Connection, [SpaceID]) -> Void
    var addWindows: (Connection, SpaceID, [Int]) -> Void
    var spaceDestroy: (Connection, SpaceID) -> Void

    static let frameworkPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    static let requiredSymbols = [
        "SLSMainConnectionID", "SLSSpaceCreate", "SLSSpaceSetAbsoluteLevel", "SLSShowSpaces", "SLSHideSpaces",
        "SLSSpaceAddWindowsAndRemoveFromSpaces", "SLSSpaceDestroy",
    ]

    enum LoadResult {
        case loaded(SkyLightAPI)
        /// Framework ya da semboller bulunamadı (adlarıyla).
        case missing([String])
    }

    /// Sembol çözücü: ad → adres. Varsayılan `dlopen` + `dlsym`; testler sahte çözücü verir.
    typealias Resolver = (String) -> UnsafeMutableRawPointer?

    /// Framework tanıtıcısı süreç boyunca açık kalır (semboller ona bağlı).
    nonisolated(unsafe) private static var handle: UnsafeMutableRawPointer?
    private static let lock = NSLock()

    static func systemResolver() -> Resolver? {
        lock.lock()
        defer { lock.unlock() }
        if handle == nil { handle = dlopen(frameworkPath, RTLD_LAZY) }
        guard let handle else { return nil }
        return { dlsym(handle, $0) }
    }

    private typealias FnMainConnection = @convention(c) () -> Int32
    private typealias FnSpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias FnSpaceSetLevel = @convention(c) (Int32, UInt64, Int32) -> Void
    private typealias FnSpaces = @convention(c) (Int32, CFArray) -> Void
    private typealias FnAddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias FnSpaceDestroy = @convention(c) (Int32, UInt64) -> Void

    static func load(resolver: Resolver? = systemResolver()) -> LoadResult {
        guard let resolver else { return .missing(["dlopen SkyLight"]) }
        let missing = requiredSymbols.filter { resolver($0) == nil }
        guard missing.isEmpty else { return .missing(missing) }
        func fn<T>(_ name: String, _: T.Type) -> T { unsafeBitCast(resolver(name)!, to: T.self) }
        let main = fn("SLSMainConnectionID", FnMainConnection.self)
        let create = fn("SLSSpaceCreate", FnSpaceCreate.self)
        let level = fn("SLSSpaceSetAbsoluteLevel", FnSpaceSetLevel.self)
        let show = fn("SLSShowSpaces", FnSpaces.self)
        let hide = fn("SLSHideSpaces", FnSpaces.self)
        let add = fn("SLSSpaceAddWindowsAndRemoveFromSpaces", FnAddWindows.self)
        let destroy = fn("SLSSpaceDestroy", FnSpaceDestroy.self)
        func spaces(_ ids: [UInt64]) -> CFArray { ids.map { NSNumber(value: $0) } as CFArray }
        return .loaded(SkyLightAPI(
            mainConnection: { main() },
            // 1: kullanıcı alanı türü (S5'te doğrulanan değer).
            spaceCreate: { create($0, 1, nil) },
            spaceSetAbsoluteLevel: { level($0, $1, $2) },
            showSpaces: { show($0, spaces($1)) },
            hideSpaces: { hide($0, spaces($1)) },
            // 7: pencereyi diğer bütün alanlardan çıkar (S5).
            addWindows: { add($0, $1, $2.map { NSNumber(value: $0) } as CFArray, 7) },
            spaceDestroy: { destroy($0, $1) }))
    }
}
