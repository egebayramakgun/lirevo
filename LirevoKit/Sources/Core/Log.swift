// SPDX-License-Identifier: GPL-3.0-or-later

import os

/// Log kategorileri: alt sistem başına bir kategori (docs/trd.md §7).
///
/// Akışı izlemek için:
/// `log stream --level debug --predicate 'subsystem BEGINSWITH "<bundle id>" AND category == "lyrics"'`
public enum LogCategory: String, CaseIterable, Sendable {
    case app
    case eventBus
    case health
    case featureFlags
    case persistence
    case nowPlaying
    case lyrics
    case palette
    case audio
    case scene
    case rendering
    case presentation
    case lockScreen
    case platform
    case power
    case language
    case network
    case updates
    case capabilities
}

/// `os.Logger` fabrikası. Subsystem bundle ID'dir; kodda sabit yazılmaz (`AppInfo`).
///
/// Gizlilik kuralı: Şarkı adı, sanatçı, söz metni, dosya yolu gibi değerler `privacy: .private`
/// ile (os.Logger'ın dinamik dizgiler için varsayılanı) loglanır; yalnız kimlik içermeyen
/// sayısal/teşhis değerleri `.public` yapılır. Teşhis paketi bu ayrıma güvenir (docs/trd.md §7).
public enum Log {
    /// Tüm kategorilerin ortak subsystem'i.
    public static var subsystem: String { AppInfo.current.bundleIdentifier }

    public static func logger(_ category: LogCategory) -> Logger {
        Logger(subsystem: subsystem, category: category.rawValue)
    }
}
