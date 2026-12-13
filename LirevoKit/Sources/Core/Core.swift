// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// `Core` modülünün ad alanı. Modül içeriği ilgili görevlerde eklenir (bkz. `docs/trd.md` §3).
public enum CoreModule {
    public static let name = "Core"
}

/// `UserDefaults` iş parçacığı güvenlidir (Apple belgeleri) ama SDK'da `Sendable` değildir. Aktörlere (ör.
/// `SceneStore`) ana iş parçacığıyla paylaşılan aynı nesneyi verebilmek için.
extension UserDefaults: @retroactive @unchecked Sendable {}
