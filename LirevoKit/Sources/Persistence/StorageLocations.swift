// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// `Persistence` modülünün ad alanı.
public enum PersistenceModule {
    public static let name = "Persistence"
}

/// Disk yerleşimi (docs/backend_schema.md §1). Klasör ve dosya adları ürün adından türetilir;
/// kodda sabit yazılmaz (CLAUDE.md, karar 4).
public struct StorageLocations: Sendable, Equatable {
    /// `~/Library/Application Support/<Ürün adı>/`
    public let applicationSupport: URL
    /// `~/Library/Caches/<Ürün adı>/`
    public let caches: URL
    /// Veritabanı dosyasının kökü: ürün adının küçük harfli hâli (ör. `lirevo`).
    public let fileStem: String

    public init(appName: String, applicationSupportRoot: URL, cachesRoot: URL) {
        let folder = appName.isEmpty ? "App" : appName
        applicationSupport = applicationSupportRoot.appending(path: folder, directoryHint: .isDirectory)
        caches = cachesRoot.appending(path: folder, directoryHint: .isDirectory)
        fileStem = folder.lowercased()
    }

    /// Çalışan uygulamanın konumları.
    public static var current: StorageLocations {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return StorageLocations(appName: AppInfo.current.name, applicationSupportRoot: support, cachesRoot: caches)
    }

    /// `<fileStem>.sqlite`: önbellekler ve parça bazlı veriler.
    public var databaseURL: URL { applicationSupport.appending(path: "\(fileStem).sqlite") }
    /// Kullanıcı sahneleri (`*.lirevoscene`).
    public var scenesDirectory: URL { applicationSupport.appending(path: "scenes", directoryHint: .isDirectory) }
    /// Tohum sözlüğe kullanıcı eklemeleri.
    public var symbolsDirectory: URL { applicationSupport.appending(path: "symbols", directoryHint: .isDirectory) }
    /// Son teşhis paketleri (en fazla 5).
    public var diagnosticsDirectory: URL { applicationSupport.appending(path: "diagnostics", directoryHint: .isDirectory) }
    /// Küçültülmüş kapaklar (LRU 200 MB).
    public var artworkCacheDirectory: URL { caches.appending(path: "artwork", directoryHint: .isDirectory) }
}
