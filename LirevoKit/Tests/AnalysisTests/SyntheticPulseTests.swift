// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Testing
@testable import Analysis

@Suite struct SyntheticPulseTests {
    @Test func breathOscillatesAtHalfHertz() {
        var pulse = SyntheticPulse()
        let frames = stride(from: 0.0, to: 4.0, by: 1.0 / 60).map { pulse.frame(at: $0, onsets: []) }
        #expect(frames.allSatisfy { $0.isSynthetic && !$0.beat && $0.flux == 0 && $0.tempoBPM == nil })
        #expect(frames.allSatisfy { SyntheticPulse.breathRange.contains($0.rms) })
        // Tepeler 2 sn arayla (0,5 Hz): t = 0,5 ve 2,5.
        let peaks = frames.indices.dropFirst().dropLast().filter { frames[$0].rms > frames[$0 - 1].rms && frames[$0].rms >= frames[$0 + 1].rms }
        let times = peaks.map { frames[$0].time }
        #expect(times.count == 2)
        if times.count == 2 { #expect(abs(times[1] - times[0] - 2) < 0.05) }
    }

    @Test func wordOnsetGivesExactlyOneBeatThenDecays() {
        var pulse = SyntheticPulse()
        let onsets = [1.0, 2.2]
        var beats: [Double] = []
        var rmsAfter: [Float] = []
        for t in stride(from: 0.0, to: 3.0, by: 1.0 / 60) {
            let frame = pulse.frame(at: t, onsets: onsets.filter { $0 > t - 0.2 && $0 <= t })
            if frame.beat { beats.append(t) }
            if t > 1.0 && t < 1.6 { rmsAfter.append(frame.rms) }
        }
        #expect(beats.count == 2)
        #expect(abs(beats[0] - 1.0) < 1.0 / 60 + 1e-9 && abs(beats[1] - 2.2) < 1.0 / 60 + 1e-9)
        // Nabız başlangıçtan sonra söner (nefes dalgası da düşüş evresinde değil: genel eğilim azalıyor).
        #expect((rmsAfter.first ?? 0) > (rmsAfter.last ?? 1))
    }
}

@Suite struct SyntheticFallbackServiceTests {
    static let isCI = ProcessInfo.processInfo.environment["CI"] != nil

    private func collect(_ stream: AsyncStream<AnalysisFrame>, count: Int, timeout: Double = 3) async -> [AnalysisFrame] {
        await withTaskGroup(of: [AnalysisFrame].self) { group in
            group.addTask {
                var out: [AnalysisFrame] = []
                for await frame in stream {
                    out.append(frame)
                    if out.count >= count { break }
                }
                return out
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return []
            }
            var result: [AnalysisFrame] = []
            for await partial in group where !partial.isEmpty || result.isEmpty {
                result = partial
                group.cancelAll()
                break
            }
            return result
        }
    }

    /// Kabul ölçütü (M3-T5): izin yokken `isSynthetic = true` kareler akıyor.
    @Test func syntheticFramesFlowWithoutPermission() async {
        let bus = EventBus()
        let frames = bus.subscribe(to: AnalysisFrame.self, bufferLimit: 512)
        let service = AudioAnalysisService(eventBus: bus, source: FakeCaptureSource(samples: []), enabled: false)
        service.setActive(true)
        #expect(service.isSynthesizing)
        let received = await collect(frames, count: 30, timeout: Self.isCI ? 20 : 3)
        #expect(received.count == 30)
        #expect(received.allSatisfy { $0.isSynthetic })
        // ~60 Hz
        let span = (received.last?.time ?? 0) - (received.first?.time ?? 0)
        // Üst sınır yalnız yerelde: yüklü CI makinesinde zamanlayıcı gecikir.
        #expect(span > 0.35 && (Self.isCI || span < 0.8), "\(span)")
        service.setActive(false)
        #expect(!service.isSynthesizing)
    }

    @Test func nothingIsPublishedWhenNotPlaying() async {
        let bus = EventBus()
        let frames = bus.subscribe(to: AnalysisFrame.self)
        let service = AudioAnalysisService(eventBus: bus, source: FakeCaptureSource(samples: []), enabled: false)
        service.setActive(false)
        #expect(!service.isSynthesizing)
        #expect(await collect(frames, count: 1, timeout: 0.3).isEmpty)
    }

    @Test func silenceSwitchesToSyntheticAndRealAudioSwitchesBack() async {
        let bus = EventBus()
        let frames = bus.subscribe(to: AnalysisFrame.self, bufferLimit: 8192)
        // 5 sn sessizlik 2 kat hızla: yedek nabız ~1 sn açık kalır (yük altında da gözlenebilir).
        let zeros = [Float](repeating: 0, count: Int(5 * 48_000.0))
        let (music, _) = Metronome.render(bpm: 110, seconds: 4, background: .noise)
        let service = AudioAnalysisService(eventBus: bus, source: FakeCaptureSource(samples: zeros + music, speed: 2), enabled: true)
        service.setActive(true)

        var sawSynthetic = false, sawRealAfter = false
        var lastKind: Bool?
        var switches = 0
        let deadline = Date().addingTimeInterval(Self.isCI ? 40 : 8)
        for await frame in frames {
            if frame.isSynthetic { sawSynthetic = true } else if sawSynthetic { sawRealAfter = true }
            if let lastKind, lastKind != frame.isSynthetic { switches += 1 }
            lastKind = frame.isSynthetic
            if sawRealAfter || Date() > deadline { break }
        }
        #expect(sawSynthetic, "sessizlikte yedek nabız başlamadı")
        #expect(sawRealAfter, "ses gelince gerçek karelere dönülmedi")
        // Gerçek ve sentetik kareler birbirine karışmaz: tek geçiş (sentetik → gerçek) beklenir.
        #expect(switches <= 2, "\(switches) geçiş")
        service.setActive(false)
    }

    @Test func wordOnsetsBecomeBeats() async {
        let bus = EventBus()
        let frames = bus.subscribe(to: AnalysisFrame.self, bufferLimit: 512)
        let clock = OSAllocatedUnfairLock(initialState: 0.0)
        let service = AudioAnalysisService(
            eventBus: bus, source: FakeCaptureSource(samples: []), enabled: false,
            now: { clock.withLock { $0 += 1.0 / 60; return $0 } })
        service.setWordOnsets { from, to in [0.5, 1.0].filter { $0 > from && $0 <= to } }
        service.setActive(true)
        let received = await collect(frames, count: 80)
        #expect(received.filter(\.beat).count == 2)
        service.setActive(false)
    }
}
