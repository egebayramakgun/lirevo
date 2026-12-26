// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Testing
@testable import Rendering

/// M8-T2: `noMetal` hatası — ışık ve söz renderer'ları kurulamaz (hata fırlatır, çökmez). Uygulama ışığı
/// `unavailable(metal)` yapar, sözler SwiftUI yedeğine düşer (`MetalLyricsView`).
@MainActor
struct MetalFaultTests {
    @Test func renderersFailWithoutMetal() {
        FaultInjection.$override.withValue([.noMetal]) {
            #expect(throws: (any Error).self) { try RimLightRenderer() }
            #expect(throws: (any Error).self) { try LyricsMetalRenderer() }
        }
        #expect((try? LyricsMetalRenderer()) != nil)            // hata yokken kurulur
    }
}
