// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Core
import Foundation
import Testing
@testable import Lirevo

@MainActor
@Suite struct AnalysisMonitorTests {
    final class Clock { var t = 100.0 }

    private func frame(beat: Bool = false, synthetic: Bool = false, tempo: Float? = nil, rms: Float = 0.2) -> AnalysisFrame {
        AnalysisFrame(time: 0, rms: rms, bands: Array(repeating: 0.5, count: 32), flux: 0.1, beat: beat,
                      beatConfidence: beat ? 0.8 : 0, tempoBPM: tempo, energyRatio: 1.1, isSynthetic: synthetic)
    }

    @Test func summarizesRealAndSyntheticFrames() {
        let clock = Clock()
        let monitor = AnalysisMonitor(eventBus: EventBus(), now: { clock.t })
        #expect(monitor.mode == .idle)
        monitor.ingest(frame(tempo: 128))
        #expect(monitor.mode == .analyzing && monitor.tempoBPM == 128 && monitor.energyRatio == 1.1)
        clock.t += 0.05
        monitor.ingest(frame(synthetic: true))
        #expect(monitor.mode == .synthetic && monitor.tempoBPM == nil)
    }

    @Test func throttlesUpdatesButNeverDropsBeats() {
        let clock = Clock()
        let monitor = AnalysisMonitor(eventBus: EventBus(), now: { clock.t })
        monitor.ingest(frame(rms: 0.1))
        clock.t += 0.01                     // < 1/30 sn: yansıtılmaz
        monitor.ingest(frame(rms: 0.9))
        #expect(monitor.rms == 0.1)
        clock.t += 0.005
        monitor.ingest(frame(beat: true, rms: 0.5))   // vuruş her zaman yansıtılır
        #expect(monitor.rms == 0.5 && monitor.beatGlow == 1 && monitor.beatConfidence == 0.8)
    }

    @Test func beatGlowDecaysAndIdleAfterFramesStop() {
        let clock = Clock()
        let monitor = AnalysisMonitor(eventBus: EventBus(), now: { clock.t })
        monitor.ingest(frame(beat: true))
        clock.t += 0.15
        monitor.tick()
        #expect(abs(monitor.beatGlow - 0.5) < 1e-9)
        clock.t += 1.2
        monitor.tick()
        #expect(monitor.beatGlow == 0 && monitor.mode == .idle && monitor.framesPerSecond == 0)
    }

    @Test func countsFramesPerSecondAndObservedBeats() {
        let clock = Clock()
        let monitor = AnalysisMonitor(eventBus: EventBus(), now: { clock.t })
        for i in 0..<94 {
            clock.t += 1.0 / 94
            monitor.ingest(frame(beat: i % 47 == 0))
        }
        #expect(monitor.framesPerSecond >= 90 && monitor.framesPerSecond <= 95)
        #expect(monitor.beatsPerMinuteObserved == 12)   // 10 sn pencerede 2 vuruş × 6
    }

    @Test func stoppingPlaybackGoesIdle() {
        let monitor = AnalysisMonitor(eventBus: EventBus())
        monitor.ingest(frame())
        monitor.setPlaying(false)
        #expect(monitor.mode == .idle)
    }

    @Test func subscribesOnlyWhileAViewIsOpen() async {
        let bus = EventBus()
        let monitor = AnalysisMonitor(eventBus: bus)
        #expect(bus.subscriberCount(for: AnalysisFrame.self) == 0)
        monitor.start()
        monitor.start()
        #expect(bus.subscriberCount(for: AnalysisFrame.self) == 1)
        monitor.stop()
        #expect(bus.subscriberCount(for: AnalysisFrame.self) == 1)   // ikinci görünüm hâlâ açık
        monitor.stop()
        for _ in 0..<50 where bus.subscriberCount(for: AnalysisFrame.self) > 0 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(bus.subscriberCount(for: AnalysisFrame.self) == 0)
    }
}
