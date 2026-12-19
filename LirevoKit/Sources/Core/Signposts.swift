// SPDX-License-Identifier: GPL-3.0-or-later

import os

/// Performans aralıkları (M8-T1, docs/trd.md §6): Instruments'ta "Points of Interest"/"os_signpost" ile görünür.
///
/// Yalnız ana iş parçacığında ve ana olmayan görev akışlarında kullanılır; gerçek zamanlı ses iş parçacığında
/// kullanılmaz (CLAUDE.md: orada kilit/ayırma yok).
public enum Signposts {
    public static func signposter(_ category: LogCategory) -> OSSignposter {
        OSSignposter(subsystem: Log.subsystem, category: category.rawValue)
    }

    public static let rendering = signposter(.rendering)
    public static let nowPlaying = signposter(.nowPlaying)
}
