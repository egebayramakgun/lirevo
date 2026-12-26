// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing

extension Trait where Self == ConditionTrait {
    /// GPU süre bütçesi yalnız gerçek Mac'te ölçülür: CI'ın sanal GPU'su bütçeyi hiçbir zaman tutturamaz ve CI hep kırmızı
    /// kalıyordu. Yerelde her çalıştırmada koşar.
    static var realGPU: Self {
        .enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "GPU süresi CI'da ölçülmez")
    }
}
