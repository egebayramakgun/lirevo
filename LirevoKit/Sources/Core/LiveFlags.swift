// SPDX-License-Identifier: GPL-3.0-or-later

import os

/// Çalışırken değişebilen özellik bayrakları (M8-T3): uzak kapatma dosyası gelince yeniden başlatma gerekmez.
///
/// Özellikler bayrağı kurulurken değil, kullanırken okur.
public final class LiveFlags: Sendable {
    private let state: OSAllocatedUnfairLock<FeatureFlags>

    public init(_ flags: FeatureFlags = .default) {
        state = OSAllocatedUnfairLock(initialState: flags)
    }

    public var current: FeatureFlags { state.withLock { $0 } }

    public subscript(flag: FeatureFlag) -> Bool { current[flag] }

    public func set(_ flags: FeatureFlags) { state.withLock { $0 = flags } }
}
