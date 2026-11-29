// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Analysis

@Suite struct EnergyEnvelopeTests {
    let rate = 48_000.0 / 512
    var dt: Double { 1 / rate }

    /// `seconds` boyunca `rms(t)` ile kare besler; her karedeki (zaman, oran, yükseliş) döner.
    func feed(_ envelope: inout EnergyEnvelope, from start: Double, seconds: Double, _ rms: (Double) -> Float)
        -> [(t: Double, ratio: Float, rising: Bool)] {
        var out: [(Double, Float, Bool)] = []
        var t = start
        while t < start + seconds - 1e-9 {
            let r = envelope.add(rms: rms(t - start), time: t)
            out.append((t, r, envelope.isRising))
            t += dt
        }
        return out
    }

    /// Kabul ölçütü (M3-T4): 8 sn sabit sesin ardından 4 sn'lik crescendo (RMS 0,1 → 0,4) yükseliş olarak
    /// algılanır; sabit bölümde algılanmaz.
    @Test func crescendoIsDetected() {
        var envelope = EnergyEnvelope()
        let steady = feed(&envelope, from: 0, seconds: 8) { _ in 0.1 }
        #expect(steady.allSatisfy { !$0.rising })
        #expect(steady.suffix(100).allSatisfy { abs($0.ratio - 1) < 0.01 })

        let crescendo = feed(&envelope, from: 8, seconds: 4) { s in Float(0.1 + 0.3 * s / 4) }
        let firstRise = crescendo.first { $0.rising }
        #expect(firstRise != nil, "crescendo algılanmadı")
        // Yükseliş crescendo başladıktan sonra ve 3 sn içinde algılanır.
        if let firstRise { #expect(firstRise.t > 8 && firstRise.t < 11, "algılama \(firstRise.t) sn") }
        #expect((crescendo.last?.ratio ?? 0) > 1.5)
    }

    @Test func steadyAndDecrescendoAreNotRising() {
        var envelope = EnergyEnvelope()
        _ = feed(&envelope, from: 0, seconds: 10) { _ in 0.3 }
        let down = feed(&envelope, from: 10, seconds: 4) { s in Float(0.3 - 0.2 * s / 4) }
        #expect(down.allSatisfy { !$0.rising })
        #expect((down.last?.ratio ?? 2) < 0.8)
    }

    @Test func silenceGivesNeutralRatio() {
        var envelope = EnergyEnvelope()
        let quiet = feed(&envelope, from: 0, seconds: 10) { _ in 0 }
        #expect(quiet.allSatisfy { $0.ratio == 1 && !$0.rising })
    }

    @Test func warmUpKeepsRatioNeutral() {
        var envelope = EnergyEnvelope()
        // Sessizlikten sonra ses başlar: uzun pencerede 2 sn birikmeden yükseliş bildirilmez.
        let start = feed(&envelope, from: 0, seconds: 1.9) { s in s < 0.5 ? 0.01 : 0.4 }
        #expect(start.allSatisfy { $0.ratio == 1 && !$0.rising })
    }

    @Test func hysteresisPreventsFlicker() {
        var envelope = EnergyEnvelope()
        _ = feed(&envelope, from: 0, seconds: 8) { _ in 0.1 }
        // Uzun ort. (6·0,10 + 2·0,15)/8 = 0,1125 → oran 0,15/0,1125 ≈ 1,33 > 1,3
        _ = feed(&envelope, from: 8, seconds: 2) { _ in 0.15 }
        #expect(envelope.isRising)
        // Eşiğin hemen altında dalgalanan seviye: kapanmaz (1,15'in üstünde kaldıkça).
        let wobble = feed(&envelope, from: 10, seconds: 1) { s in Float(0.135 + 0.01 * sin(s * 40)) }
        var toggles = 0
        for (a, b) in zip(wobble, wobble.dropFirst()) where a.rising != b.rising { toggles += 1 }
        #expect(toggles <= 1)
    }

    @Test func longGapResetsHistory() {
        var envelope = EnergyEnvelope()
        _ = feed(&envelope, from: 0, seconds: 8) { _ in 0.05 }
        // 3 sn boşluk (duraklatma) sonra yüksek ses: eski sessiz geçmiş yüzünden sahte yükseliş olmamalı.
        let after = feed(&envelope, from: 11, seconds: 3) { _ in 0.4 }
        #expect(after.allSatisfy { !$0.rising })
    }

    @Test func writesRatioIntoFrames() {
        var envelope = EnergyEnvelope()
        var frame = AnalysisFrame(time: 0, rms: 0.2, bands: [], flux: 0)
        envelope.process(&frame)
        #expect(frame.energyRatio == 1)
    }

    @Test func endToEndWithRealSignal() {
        // 8 sn sabit sinüs, ardından 4 sn genliği dört katına çıkan sinüs → FFT → zarf.
        let rate = 48_000.0
        let steady = (0..<Int(8 * rate)).map { Float(0.1 * sin(2 * .pi * 440 * Double($0) / rate)) }
        let rise = (0..<Int(4 * rate)).map { i -> Float in
            let s = Double(i) / rate
            return Float((0.1 + 0.3 * s / 4) * sin(2 * .pi * 440 * (8 + s)))
        }
        let framer = SpectrumFramer()
        var envelope = EnergyEnvelope()
        var frames = framer.append(steady, time: 0) + framer.append(rise, time: 8)
        for i in frames.indices { envelope.process(&frames[i]) }
        #expect(frames.filter { $0.time < 7.9 }.allSatisfy { abs($0.energyRatio - 1) < 0.02 })
        #expect((frames.last?.energyRatio ?? 0) > 1.3)
        #expect(envelope.isRising)
    }
}
