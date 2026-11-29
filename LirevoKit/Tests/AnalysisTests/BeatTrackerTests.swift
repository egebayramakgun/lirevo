// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Analysis

/// Program üretimi metronom kayıtları (M3-T3 kabul ölçütü: ≥ %90 vuruş tespiti).
enum Metronome {
    enum Background: String, CaseIterable, Sendable { case none, noise, chord }

    struct Case: Sendable, CustomStringConvertible {
        let bpm: Double
        let background: Background
        var description: String { "\(Int(bpm)) BPM, \(background.rawValue)" }
    }

    static let rate = 48_000.0

    /// Tıklama: 15 ms, üstel sönen gürültü + 2 kHz; her 4. vuruş vurgulu.
    static func render(bpm: Double, seconds: Double, background: Background, offset: Double = 0.25)
        -> (samples: [Float], clicks: [Double]) {
        let count = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: count)
        var state: UInt64 = 12345
        func noise() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24) * 2 - 1
        }
        switch background {
        case .none: break
        case .noise:
            for i in 0..<count { samples[i] = 0.05 * noise() }
        case .chord:
            for i in 0..<count {
                let t = Double(i) / rate
                samples[i] = Float(0.08 * (sin(2 * .pi * 220 * t) + sin(2 * .pi * 277.2 * t) + sin(2 * .pi * 329.6 * t)))
            }
        }
        var clicks: [Double] = []
        let period = 60 / bpm
        var t = offset, n = 0
        let clickLength = Int(0.015 * rate)
        while t < seconds - 0.05 {
            clicks.append(t)
            let start = Int(t * rate)
            let gain: Float = n % 4 == 0 ? 0.8 : 0.5
            for j in 0..<clickLength where start + j < count {
                let env = Float(exp(-Double(j) / (0.003 * rate)))
                let tone = Float(sin(2 * .pi * 2000 * Double(j) / rate))
                samples[start + j] += gain * env * (0.6 * noise() + 0.4 * tone)
            }
            t += period
            n += 1
        }
        return (samples, clicks)
    }

    struct Score {
        var recall: Double
        var precision: Double
        var tempo: Double?
        var meanOffsetMs: Double
    }

    /// Kayıt → FFT → BeatTracker; ±70 ms içinde eşleşme. İlk `warmUp` saniye sayılmaz.
    static func evaluate(_ c: Case, seconds: Double = 15, warmUp: Double = 3, tolerance: Double = 0.07) -> Score {
        let (samples, clicks) = render(bpm: c.bpm, seconds: seconds, background: c.background)
        let framer = SpectrumFramer()
        var tracker = BeatTracker()
        var frames = framer.append(samples, time: 0)
        var beats: [Double] = []
        for i in frames.indices {
            tracker.process(&frames[i])
            if frames[i].beat { beats.append(frames[i].time) }
        }
        let truth = clicks.filter { $0 >= warmUp }
        let reported = beats.filter { $0 >= warmUp - tolerance && $0 <= (clicks.last ?? 0) + tolerance }
        var offsets: [Double] = []
        let hits = truth.filter { click in
            guard let nearest = reported.min(by: { abs($0 - click) < abs($1 - click) }) else { return false }
            if abs(nearest - click) <= tolerance { offsets.append(nearest - click); return true }
            return false
        }.count
        let correct = reported.filter { beat in truth.contains { abs($0 - beat) <= tolerance } }.count
        return Score(
            recall: Double(hits) / Double(max(1, truth.count)),
            precision: reported.isEmpty ? 0 : Double(correct) / Double(reported.count),
            tempo: tracker.tempoBPM,
            meanOffsetMs: offsets.isEmpty ? 0 : offsets.reduce(0, +) / Double(offsets.count) * 1000)
    }

    static let cases: [Case] = [70.0, 90, 120, 128, 150, 175].flatMap { bpm in
        Background.allCases.map { Case(bpm: bpm, background: $0) }
    }
}

@Suite struct BeatTrackerTests {
    @Test(arguments: Metronome.cases)
    func metronomeBeatsAreDetected(c: Metronome.Case) {
        let score = Metronome.evaluate(c)
        let summary = String(format: "yakalama %.0f%%, isabet %.0f%%, tempo %@, ortalama sapma %+.0f ms",
                             score.recall * 100, score.precision * 100, score.tempo.map { String(format: "%.1f", $0) } ?? "—",
                             score.meanOffsetMs)
        if ProcessInfo.processInfo.environment["LIREVO_PRINT_SCORES"] != nil { print("SKOR \(c): \(summary)") }
        #expect(score.recall >= 0.9, "\(c): \(summary)")
        #expect(score.precision >= 0.9, "\(c): \(summary)")
        #expect(abs((score.tempo ?? 0) - c.bpm) <= 2, "\(c): \(summary)")
    }

    @Test func silenceProducesNoBeats() {
        var tracker = BeatTracker()
        var beats = 0
        for i in 0..<1_000 {
            if tracker.add(flux: 0, time: Double(i) / 93.75).beat { beats += 1 }
        }
        #expect(beats == 0 && tracker.tempoBPM == nil)
    }

    @Test func steadyNoiseProducesFewBeats() {
        let (samples, _) = Metronome.render(bpm: 120, seconds: 10, background: .noise, offset: 100)   // tıklama yok
        var frames = SpectrumFramer().append(samples, time: 0)
        var tracker = BeatTracker()
        var beats = 0
        for i in frames.indices { tracker.process(&frames[i]); if frames[i].beat { beats += 1 } }
        // 10 sn'de 20 vuruş olsaydı 120 BPM olurdu; sabit gürültü bunun çok altında kalmalı.
        #expect(beats <= 5, "\(beats) sahte vuruş")
    }

    @Test func stopsPredictingAfterMusicStops() {
        let (samples, clicks) = Metronome.render(bpm: 120, seconds: 8, background: .none)
        let silence = [Float](repeating: 0, count: Int(4 * Metronome.rate))
        var frames = SpectrumFramer().append(samples + silence, time: 0)
        var tracker = BeatTracker()
        var late: [Double] = []
        for i in frames.indices {
            tracker.process(&frames[i])
            if frames[i].beat, frames[i].time > (clicks.last ?? 0) + 0.1 { late.append(frames[i].time) }
        }
        // En fazla 4 tahmin vuruşu (2 sn), sonra durur.
        #expect(late.count <= 4, "\(late)")
        #expect((late.last ?? 0) < (clicks.last ?? 0) + 2.2)
    }

    @Test func writesTempoIntoFrames() {
        let (samples, _) = Metronome.render(bpm: 120, seconds: 6, background: .none)
        var frames = SpectrumFramer().append(samples, time: 0)
        var tracker = BeatTracker()
        for i in frames.indices { tracker.process(&frames[i]) }
        #expect(frames.last?.tempoBPM != nil)
        #expect(frames.contains { $0.beat && $0.beatConfidence > 0 })
    }
}
