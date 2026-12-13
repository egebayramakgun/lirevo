// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Foundation
import Testing
@testable import SceneEngine

struct RimAnimatorTests {
    private func frame(_ t: Double, beat: Bool = false, confidence: Float = 1, energy: Float = 1) -> AnalysisFrame {
        AnalysisFrame(time: t, rms: 0.1, bands: [], flux: 0, beat: beat, beatConfidence: confidence, energyRatio: energy)
    }

    /// 60 Hz adımlarla `from…to` arasında dinamikleri toplar.
    private func run(_ a: inout RimAnimator, from: Double, to: Double) -> [(Double, RimDynamics)] {
        var out: [(Double, RimDynamics)] = []
        var t = from
        while t <= to + 1e-9 { out.append((t, a.dynamics(at: t))); t += 1.0 / 60 }
        return out
    }

    /// M6-T2: söze duyarlı modda kelime başlangıcı hafif nabız atar (genlik `wordWeight`, 30 ms yükseliş, 200 ms
    /// sönüm); nabız max(vuruş, kelime). Müzik senkronunda kelimeler yok sayılır.
    @Test func lyricReactiveAddsWordPulse() {
        var a = RimAnimator(mode: .lyricReactive, beatWeight: 0.7, softFlash: false)
        a.flashLimit = false
        a.wordOnset(at: 10)
        #expect(abs(a.wordPulse(at: 10.03) - 0.4) < 1e-9)
        #expect(a.wordPulse(at: 10.3) == 0)
        _ = a.dynamics(at: 9.9)
        let peak = a.dynamics(at: 10.03)
        #expect(abs(peak.intensityScale - (1 + RimAnimator.pulseIntensity * 0.4)) < 1e-9)
        a.wordOnset(at: 9)                                          // eski başlangıç yok sayılır
        #expect(abs(a.wordPulse(at: 10.03) - 0.4) < 1e-9)

        // Vuruş daha güçlüyse vuruş kazanır.
        a.ingest(frame(11, beat: true))
        a.wordOnset(at: 11)
        _ = a.dynamics(at: 11.0)
        let both = a.dynamics(at: 11.04)
        #expect(abs(both.intensityScale - (1 + RimAnimator.pulseIntensity * max(a.pulse(at: 11.04), a.wordPulse(at: 11.04)))) < 1e-9)

        var sync = RimAnimator(mode: .musicSync, beatWeight: 0.7, softFlash: false)
        sync.flashLimit = false
        sync.wordOnset(at: 10)
        _ = sync.dynamics(at: 9.9)
        #expect(sync.dynamics(at: 10.03).intensityScale == 1)
    }

    @Test func envelopeRisesInAttackAndDecaysToZero() {
        let a = RimAnimator.attack, d = RimAnimator.decay
        #expect(RimAnimator.envelope(-0.01, attack: a, decay: d) == 0)
        #expect(abs(RimAnimator.envelope(a / 2, attack: a, decay: d) - 0.5) < 1e-9)
        #expect(abs(RimAnimator.envelope(a, attack: a, decay: d) - 1) < 1e-9)
        #expect(abs(RimAnimator.envelope(a + d / 2, attack: a, decay: d) - 0.25) < 1e-9)
        #expect(RimAnimator.envelope(a + d, attack: a, decay: d) == 0)
        #expect(RimAnimator.envelope(5, attack: a, decay: d) == 0)
    }

    @Test func beatPulsePeaksAfterAttackAndIsGoneAfterDecay() {
        var a = RimAnimator(mode: .musicSync, beatWeight: 0.7, softFlash: false)
        _ = a.dynamics(at: 9.9)
        a.ingest(frame(10, beat: true, confidence: 1))
        let peak = a.dynamics(at: 10 + RimAnimator.attack)
        #expect(abs(peak.intensityScale - (1 + RimAnimator.pulseIntensity * 0.7)) < 1e-6)
        #expect(abs(peak.glowScale - (1 + (RimDynamics.maxGlowScale - 1) * 0.7)) < 1e-6)
        #expect(peak.glowScale <= RimDynamics.maxGlowScale)
        let after = a.dynamics(at: 10 + RimAnimator.attack + RimAnimator.decay + 0.01)
        #expect(after.glowScale == 1)
        #expect(abs(after.intensityScale - 1) < 1e-6)
    }

    @Test func pulseAmplitudeFollowsConfidenceAndWeight() {
        #expect(RimAnimator.confidenceGain(0.13) > 0.25 && RimAnimator.confidenceGain(0.13) < 0.27)
        #expect(RimAnimator.confidenceGain(0.8) == 1)
        var low = RimAnimator(beatWeight: 0.7, softFlash: false)
        low.ingest(frame(1, beat: true, confidence: 0.1))
        var none = RimAnimator(beatWeight: 0, softFlash: false)
        none.ingest(frame(1, beat: true, confidence: 1))
        #expect(abs(low.pulse(at: 1 + RimAnimator.attack) - 0.7 * 0.2) < 1e-6)
        #expect(none.pulse(at: 1 + RimAnimator.attack) == 0)
    }

    @Test func softFlashIsSlowerAndWeaker() {
        var hard = RimAnimator(beatWeight: 1, softFlash: false)
        var soft = RimAnimator(beatWeight: 1, softFlash: true)
        hard.ingest(frame(0, beat: true))
        soft.ingest(frame(0, beat: true))
        let hardPeak = stride(from: 0.0, through: 1, by: 0.001).map { hard.pulse(at: $0) }.max()!
        let softPeak = stride(from: 0.0, through: 1, by: 0.001).map { soft.pulse(at: $0) }.max()!
        #expect(abs(softPeak - RimAnimator.softGain) < 1e-3)
        #expect(hardPeak > softPeak)
        // Sert nabız 40 ms'de tepeye çıkar; yumuşak 40 ms'de hâlâ yükseliyor.
        #expect(soft.pulse(at: RimAnimator.attack) < 0.5 * softPeak)
        // Sert sönmüşken yumuşak sürüyor.
        let t = RimAnimator.attack + RimAnimator.decay + 0.01
        #expect(hard.pulse(at: t) == 0 && soft.pulse(at: t) > 0)
    }

    @Test func flowSpeedsUpBrieflyAfterBeat() {
        var plain = RimAnimator(beatWeight: 0.7)
        var beaten = RimAnimator(beatWeight: 0.7)
        _ = plain.dynamics(at: 0)
        _ = beaten.dynamics(at: 0)
        beaten.ingest(frame(0, beat: true))
        let p = run(&plain, from: 0, to: 0.5).last!.1.flowTime
        let b = run(&beaten, from: 0, to: 0.5).last!.1.flowTime
        #expect(b > p * 1.2, "vuruştan sonra akış hızlanmalı: \(b) vs \(p)")
        // Hızlanma sönümlenir: 3 sn sonra iki akış aynı hızda ilerler.
        let ps = run(&plain, from: 0.5 + 1.0 / 60, to: 3).suffix(2).map(\.1.flowTime)
        let bs = run(&beaten, from: 0.5 + 1.0 / 60, to: 3).suffix(2).map(\.1.flowTime)
        #expect(abs((bs[1] - bs[0]) - (ps[1] - ps[0])) < 1e-5)
        // Akış hiç geri gitmez.
        var c = RimAnimator()
        let samples = run(&c, from: 0, to: 2).map(\.1.flowTime)
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func energyRiseBrightensSmoothlyAndReturns() {
        var a = RimAnimator()
        _ = a.dynamics(at: 0)
        a.ingest(frame(0, energy: 1.5))
        let first = a.dynamics(at: 1.0 / 60).intensityScale
        #expect(first > 1 && first < 1.02, "sıçrama yok: \(first)")
        // Kareler gelmeye devam ederken 3 sn sonra ~1,2.
        var t = 1.0 / 60
        while t < 3 { t += 1.0 / 60; a.ingest(frame(t, energy: 1.5)); _ = a.dynamics(at: t) }
        #expect(abs(a.dynamics(at: t + 0.001).intensityScale - RimAnimator.energyBoost) < 0.01)
        // Eşiğin altı → nötre döner.
        while t < 6 { t += 1.0 / 60; a.ingest(frame(t, energy: 1.1)); _ = a.dynamics(at: t) }
        #expect(abs(a.dynamics(at: t + 0.001).intensityScale - 1) < 0.01)
    }

    @Test func staleFramesReleaseEnergyBoost() {
        var a = RimAnimator()
        var t = 0.0
        while t < 3 { t += 1.0 / 60; a.ingest(frame(t, energy: 2)); _ = a.dynamics(at: t) }
        let samples = run(&a, from: t + 1.0 / 60, to: t + 5)
        #expect(abs(samples.last!.1.intensityScale - 1) < 0.01)
    }

    @Test func idleIsStaticAndNotContinuous() {
        var a = RimAnimator(mode: .idle)
        a.ingest(frame(0, beat: true, energy: 2))
        let samples = run(&a, from: 0, to: 2).map(\.1)
        #expect(samples.allSatisfy { $0 == samples[0] })
        #expect(samples[0].isContinuous == false)
        #expect(samples[0].intensityScale == 1 && samples[0].glowScale == 1)
    }

    @Test func idleKeepsFlowPositionFromPreviousMode() {
        var a = RimAnimator(mode: .musicSync)
        let before = run(&a, from: 0, to: 1).last!.1.flowTime
        a.mode = .idle
        #expect(a.dynamics(at: 1.5).flowTime == before)
    }

    @Test func breatheFollowsSixSecondWaveIgnoringBeats() {
        var a = RimAnimator(mode: .breathe)
        a.ingest(frame(0, beat: true, energy: 2))
        let samples = run(&a, from: 0, to: 12)
        let scales = samples.map(\.1.intensityScale)
        #expect(abs(scales.min()! - RimAnimator.breatheFloor) < 0.01)
        #expect(abs(scales.max()! - 1) < 0.01)
        #expect(samples.allSatisfy { $0.1.glowScale == 1 && $0.1.isContinuous })
        // Periyot 6 sn: t ile t+6 aynı.
        var b = RimAnimator(mode: .breathe)
        let x = b.dynamics(at: 100.4).intensityScale
        let y = b.dynamics(at: 106.4).intensityScale
        #expect(abs(x - y) < 1e-9)
    }

    @Test func repeatedTimeDoesNotAdvanceState() {
        var a = RimAnimator()
        _ = a.dynamics(at: 0)
        let x = a.dynamics(at: 0.5)
        #expect(a.dynamics(at: 0.5) == x)
        #expect(a.dynamics(at: 0.4) == x)
    }

    @Test func lyricReactiveBehavesLikeMusicSyncForNow() {
        var m = RimAnimator(mode: .musicSync)
        var l = RimAnimator(mode: .lyricReactive)
        for a in [0.0, 0.5] { m.ingest(frame(a, beat: true)); l.ingest(frame(a, beat: true)) }
        #expect(run(&m, from: 0, to: 1).map(\.1) == run(&l, from: 0, to: 1).map(\.1))
    }

    /// Düşük güç bütçesi (M4-T7): nabız parıltıyı genişletmez, parlaklık korunur.
    @Test func limitGlowKeepsBrightnessWithoutWidening() {
        var a = RimAnimator(beatWeight: 1, softFlash: false)
        a.flashLimit = false
        var b = a
        b.limitGlow = true
        for x in [0.0] { a.ingest(AnalysisFrame(time: x, rms: 0, bands: [], flux: 0, beat: true, beatConfidence: 1)); b.ingest(AnalysisFrame(time: x, rms: 0, bands: [], flux: 0, beat: true, beatConfidence: 1)) }
        let full = a.dynamics(at: RimAnimator.attack), limited = b.dynamics(at: RimAnimator.attack)
        #expect(full.glowScale > 1 && limited.glowScale == 1)
        #expect(abs(full.intensityScale * full.glowScale - limited.intensityScale) < 1e-9)
    }

    @Test func softFlashIsTheDefault() {
        #expect(RimAnimator().softFlash)
    }

    @Test func modeRawValuesMatchSchema() {
        #expect(RimAnimationMode.allCases.map(\.rawValue) == ["musicSync", "lyricReactive", "idle", "breathe"])
    }
}
