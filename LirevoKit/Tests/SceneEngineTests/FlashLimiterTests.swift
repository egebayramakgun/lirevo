// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Foundation
import Testing
@testable import SceneEngine

struct FlashLimiterTests {
    private static let step = 1.0 / 120

    /// Sınırlayıcıdan bağımsız sayaç: aynı tanım (dönüm noktasından eşik üstü sapma, uç değere kayan dönüm noktası).
    private static func changeTimes(_ samples: [(Double, Double)], threshold: Double) -> [Double] {
        guard let first = samples.first else { return [] }
        var anchor = first.1, direction = 0
        var times: [Double] = []
        for (t, y) in samples.dropFirst() {
            if (direction == 1 && y > anchor) || (direction == -1 && y < anchor) {
                anchor = y
            } else if abs(y - anchor) > threshold {
                times.append(t)
                direction = y > anchor ? 1 : -1
                anchor = y
            }
        }
        return times
    }

    /// Her 1 sn'lik kayan penceredeki en yüksek değişim sayısı.
    private static func maxPerSecond(_ times: [Double]) -> Int {
        times.map { start in times.filter { $0 >= start && $0 < start + 1 }.count }.max() ?? 0
    }

    private static func run(_ limiter: inout FlashLimiter, seconds: Double, _ input: (Double) -> Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        var t = 0.0
        while t < seconds {
            out.append((t, limiter.limit(input(t), at: t, dt: out.isEmpty ? 0 : step)))
            t += step
        }
        return out
    }

    /// Kabul ölçütü (M4-T5): 10 Hz kare dalga (20 değişim/sn = 10 flaş/sn) girişinde çıktı ≤ 3 flaş/sn (≤ 6 değişim).
    @Test func tenHertzSquareWaveIsLimitedToThreeFlashesPerSecond() {
        var limiter = FlashLimiter()
        let square: (Double) -> Double = { t in Int(t * 20) % 2 == 0 ? 1 : 1.75 }
        let output = Self.run(&limiter, seconds: 6, square)
        let inChanges = Self.changeTimes(output.map { ($0.0, square($0.0)) }, threshold: FlashLimiter.threshold)
        #expect(Self.maxPerSecond(inChanges) >= 19)                 // girdi gerçekten 20 değişim/sn
        let outChanges = Self.changeTimes(output, threshold: FlashLimiter.threshold)
        #expect(Self.maxPerSecond(outChanges) <= 2 * FlashLimiter.maxFlashes, "\(outChanges)")
        #expect(output.allSatisfy { $0.1 >= 1 - 1e-9 && $0.1 <= 1.75 + 1e-9 })
    }

    @Test func slowAndSmallChangesPassUnchanged() {
        var slow = FlashLimiter()
        let wave: (Double) -> Double = { t in 1 + 0.35 * (0.5 - 0.5 * cos(2 * .pi * t)) }   // 1 Hz, 2 değişim/sn
        #expect(Self.run(&slow, seconds: 5, wave).allSatisfy { abs($0.1 - wave($0.0)) < 1e-12 })
        var small = FlashLimiter()
        let ripple: (Double) -> Double = { t in Int(t * 20) % 2 == 0 ? 1 : 1.15 }          // 10 Hz ama küçük
        #expect(Self.run(&small, seconds: 3, ripple).allSatisfy { abs($0.1 - ripple($0.0)) < 1e-12 })
    }

    @Test func saturatedRedUsesStricterThreshold() {
        #expect(FlashLimiter.isSaturatedRed(SIMD3(1, 0.05, 0.05)))
        #expect(!FlashLimiter.isSaturatedRed(SIMD3(1, 0.15, 0.35)))
        #expect(!FlashLimiter.isSaturatedRed(SIMD3(0, 0, 0)))
        var red = FlashLimiter()
        red.saturatedRed = true
        let ripple: (Double) -> Double = { t in Int(t * 20) % 2 == 0 ? 1 : 1.15 }
        let output = Self.run(&red, seconds: 4, ripple)
        let changes = Self.changeTimes(output, threshold: FlashLimiter.redThreshold)
        #expect(Self.maxPerSecond(changes) <= 2 * FlashLimiter.maxFlashes)
        #expect(output.contains { abs($0.1 - ripple($0.0)) > 0.01 })   // gerçekten sınırladı
    }

    @Test func releasesAfterInputCalms() {
        var limiter = FlashLimiter()
        let input: (Double) -> Double = { t in t < 2 ? (Int(t * 20) % 2 == 0 ? 1 : 1.75) : 1.3 }
        let output = Self.run(&limiter, seconds: 5, input)
        #expect(abs(output.last!.1 - 1.3) < 1e-3)
    }

    /// Gerçek nabız dizisi: her nabız bir flaştır (yükseliş + sönüş). Tam güvenle 300 BPM (5 flaş/sn) sınırlanır;
    /// 120 BPM (2 flaş/sn) hiç değişmeden geçer. (Vuruş izleyici 70–180 BPM üretir; 300 yalnız sınama için.)
    @Test func animatorLimitsFastFullPulses() {
        func brightness(bpm: Double) -> (limited: [(Double, Double)], raw: [(Double, Double)]) {
            var a = RimAnimator(beatWeight: 1, softFlash: false)
            var limited: [(Double, Double)] = [], raw: [(Double, Double)] = []
            var t = 0.0, nextBeat = 0.0
            while t < 6 {
                let beat = t >= nextBeat
                if beat { nextBeat += 60 / bpm }
                a.ingest(AnalysisFrame(time: t, rms: 0.1, bands: [], flux: 0, beat: beat, beatConfidence: 1))
                let d = a.dynamics(at: t)
                limited.append((t, d.intensityScale * d.glowScale))
                raw.append((t, (1 + RimAnimator.pulseIntensity * a.pulse(at: t)) * (1 + (RimDynamics.maxGlowScale - 1) * a.pulse(at: t))))
                t += Self.step
            }
            return (limited, raw)
        }
        let fast = brightness(bpm: 300)
        #expect(Self.maxPerSecond(Self.changeTimes(fast.raw, threshold: FlashLimiter.threshold)) >= 9)
        #expect(Self.maxPerSecond(Self.changeTimes(fast.limited, threshold: FlashLimiter.threshold)) <= 6)
        let slow = brightness(bpm: 120)
        #expect(zip(slow.limited, slow.raw).allSatisfy { abs($0.1 - $1.1) < 1e-9 })
    }

    @Test func limiterCanBeTurnedOff() {
        func run(_ limit: Bool) -> [Double] {
            var a = RimAnimator(beatWeight: 1, softFlash: false)
            a.flashLimit = limit
            var out: [Double] = []
            var t = 0.0, nextBeat = 0.0
            while t < 3 {
                let beat = t >= nextBeat
                if beat { nextBeat += 0.2 }
                a.ingest(AnalysisFrame(time: t, rms: 0.1, bands: [], flux: 0, beat: beat, beatConfidence: 1))
                let d = a.dynamics(at: t)
                out.append(d.intensityScale * d.glowScale)
                t += Self.step
            }
            return out
        }
        let on = run(true), off = run(false)
        #expect(zip(on, off).contains { abs($0 - $1) > 0.1 })
    }

    @Test func distributeKeepsProductAndGlowRange() {
        let d = RimDynamics(intensityScale: 1.4, glowScale: 1.25, flowTime: 3, isContinuous: true)
        for b in [0.8, 1.0, 1.2, 1.75, 2.5] {
            let out = RimAnimator.distribute(d, brightness: b)
            #expect(abs(out.intensityScale * out.glowScale - b) < 1e-12)
            #expect(out.glowScale >= 1 && out.glowScale <= RimDynamics.maxGlowScale)
            #expect(out.flowTime == 3)
        }
        #expect(RimAnimator.distribute(d, brightness: 1.75) == d)
    }
}
