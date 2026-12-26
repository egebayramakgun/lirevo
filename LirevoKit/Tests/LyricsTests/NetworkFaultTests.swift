// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import Lyrics

/// M8-T2: `noNetwork` hatası — HTTP isteği ağa çıkmadan "bağlantı yok" ile düşer (sağlayıcı zinciri bunu
/// "ulaşılamıyor" sayar; `ChainTests`, `LyricsServiceTests`).
struct NetworkFaultTests {
    @Test func httpFailsOffline() async {
        let fetch = HTTP.session(userAgent: "LirevoTests")
        await FaultInjection.$override.withValue([.noNetwork]) {
            do {
                _ = try await fetch(URLRequest(url: URL(string: "https://lrclib.net/api/get?track_name=x")!))
                Issue.record("istek başarılı olmamalıydı")
            } catch let error as URLError {
                #expect(error.code == .notConnectedToInternet)
            } catch {
                Issue.record("beklenmeyen hata \(error)")
            }
        }
    }
}
