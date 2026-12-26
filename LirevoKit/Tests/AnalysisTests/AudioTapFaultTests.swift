// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Testing
@testable import Analysis

/// M8-T2: `noAudioTap` hatası — tap sistem çağrısı yapmadan açılamaz (servis `unavailable` olur ve yedek nabza geçer;
/// `AudioPipelineTests`).
struct AudioTapFaultTests {
    @Test func tapFailsToStart() {
        FaultInjection.$override.withValue([.noAudioTap]) {
            let ring = AudioRingBuffer()
            #expect(throws: AudioTapError.createTap(-1)) { try AudioTapSession().start(writer: ring.writer) }
        }
    }
}
