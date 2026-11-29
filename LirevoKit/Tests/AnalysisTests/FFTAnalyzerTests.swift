// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Analysis

enum Signal {
    static let rate = 48_000.0

    static func sine(_ frequency: Double, amplitude: Float = 1, count: Int, phase: Double = 0, startIndex: Int = 0) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * frequency * Double($0 + startIndex) / rate + phase)) }
    }

    static func noise(count: Int, amplitude: Float = 0.5, seed: UInt64 = 1) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return amplitude * (Float(state >> 40) / Float(1 << 24) * 2 - 1)
        }
    }
}

@Suite struct FFTAnalyzerTests {
    let n = FFTAnalyzer.windowSize

    @Test func bandsCoverRangeWithoutGapsOrEmptyBands() {
        let analyzer = FFTAnalyzer()
        #expect(analyzer.bandBins.count == 32)
        for (a, b) in zip(analyzer.bandBins, analyzer.bandBins.dropFirst()) {
            #expect(a.upperBound == b.lowerBound)
        }
        #expect(analyzer.bandBins.allSatisfy { !$0.isEmpty })
        #expect(analyzer.bandBins.first!.lowerBound >= 1)
        #expect(analyzer.centerFrequency(ofBand: 31) <= 16_500 && analyzer.centerFrequency(ofBand: 31) > 12_000)
        // Merkezler artan sırada.
        let centers = (0..<32).map { analyzer.centerFrequency(ofBand: $0) }
        #expect(centers == centers.sorted())
    }

    @Test(arguments: [60.0, 150, 440, 1_000, 2_500, 6_000, 12_000])
    func sineLightsUpItsOwnBand(frequency: Double) {
        let analyzer = FFTAnalyzer()
        let spectrum = analyzer.analyze(Signal.sine(frequency, amplitude: 0.5, count: n))
        let peak = spectrum.bands.indices.max { spectrum.bands[$0] < spectrum.bands[$1] }!
        let binHz = Signal.rate / Double(n)
        let bin = Int((frequency / binHz).rounded())
        #expect(analyzer.bandBins[peak].contains(bin) || analyzer.bandBins[peak].contains(bin - 1) || analyzer.bandBins[peak].contains(bin + 1),
                "\(frequency) Hz tepe bandı \(peak)")
        // Yarım genlik ≈ −6 dB; kutuya denk gelmeyen frekansta ve bant sınırında enerji komşu banda taşar.
        #expect(spectrum.bandDB[peak] <= -5.9 && spectrum.bandDB[peak] > -10, "\(spectrum.bandDB[peak]) dB")
        // Uzak bantlar en az 40 dB aşağıda.
        for i in spectrum.bands.indices where abs(i - peak) > 3 {
            #expect(spectrum.bandDB[i] < spectrum.bandDB[peak] - 40, "bant \(i): \(spectrum.bandDB[i]) dB")
        }
    }

    @Test func fullScaleSineOnBinIsZeroDB() {
        let binHz = Signal.rate / Double(n)
        let spectrum = FFTAnalyzer().analyze(Signal.sine(binHz * 43, count: n))   // ~1008 Hz, kutuya tam denk
        // Bant sınırına denk gelirse bir komşu kutu yan banda geçer: en fazla −0,8 dB.
        #expect((spectrum.bandDB.max() ?? -100) <= 0.05 && (spectrum.bandDB.max() ?? -100) > -0.9, "tam ölçek: \(spectrum.bandDB.max() ?? -999) dB")
        #expect((spectrum.bands.max() ?? 0) > 0.98)
    }

    @Test(arguments: [(Float(1), Float(-0.0)), (0.1, -20), (0.01, -40)])
    func amplitudeMapsToDecibels(amplitude: Float, expectedDB: Float) {
        let binHz = Signal.rate / Double(n)
        let spectrum = FFTAnalyzer().analyze(Signal.sine(binHz * 100, amplitude: amplitude, count: n))
        let measured = spectrum.bandDB.max() ?? -100
        #expect(measured <= expectedDB + 0.05 && measured > expectedDB - 0.9, "\(measured) dB")
        #expect(abs(spectrum.rms - amplitude / Float(2).squareRoot()) < amplitude * 0.01)
    }

    @Test func silenceIsAllZero() {
        let analyzer = FFTAnalyzer()
        _ = analyzer.analyze([Float](repeating: 0, count: n))
        let spectrum = analyzer.analyze([Float](repeating: 0, count: n))
        #expect(spectrum.rms == 0 && spectrum.flux == 0 && spectrum.bands.allSatisfy { $0 == 0 })
    }

    @Test func fluxSpikesAtOnsetAndSettlesOnSteadyTone() {
        let analyzer = FFTAnalyzer()
        let silent = analyzer.analyze([Float](repeating: 0, count: n))
        #expect(silent.flux == 0)   // ilk pencere: geçmiş yok
        let onset = analyzer.analyze(Signal.sine(440, amplitude: 0.5, count: n))
        let steady = analyzer.analyze(Signal.sine(440, amplitude: 0.5, count: n, startIndex: n))
        let release = analyzer.analyze([Float](repeating: 0, count: n))
        #expect(onset.flux > 0.01)
        #expect(steady.flux < onset.flux * 0.05)
        // Sönme pozitif akı üretmez (yarım dalga doğrultma).
        #expect(release.flux == 0)
    }

    @Test func whiteNoiseIsBroadband() {
        let spectrum = FFTAnalyzer().analyze(Signal.noise(count: n))
        // Beyaz gürültüde geniş bantlar (çok kutulu) dar bantlardan güçlü; hiçbiri boş değil.
        #expect(spectrum.bands.allSatisfy { $0 > 0.2 })
        #expect(spectrum.bands[31] > spectrum.bands[0])
    }

    @Test func isDeterministic() {
        let signal = Signal.noise(count: n, seed: 9)
        #expect(FFTAnalyzer().analyze(signal) == FFTAnalyzer().analyze(signal))
    }
}

@Suite struct SpectrumFramerTests {
    @Test func producesOneFramePerHopAfterFirstWindow() {
        let framer = SpectrumFramer()
        let frames = framer.append(Signal.sine(440, amplitude: 0.5, count: 48_000), time: 100)
        // (48000 − 2048) / 512 + 1 = 90 kare
        #expect(frames.count == (48_000 - FFTAnalyzer.windowSize) / FFTAnalyzer.hopSize + 1)
        // Zaman damgası pencere merkezi, kareler arası 512/48000 sn.
        #expect(abs(frames[0].time - (100 + (2047.0 - 1024) / 48_000)) < 1e-9)
        #expect(abs(frames[1].time - frames[0].time - 512.0 / 48_000) < 1e-9)
        #expect(frames.allSatisfy { !$0.isSynthetic && $0.bands.count == 32 })
    }

    @Test func chunkSizeDoesNotChangeResult() {
        let signal = Signal.noise(count: 20_000, seed: 3)
        let whole = SpectrumFramer().append(signal, time: 5)
        let chunked = SpectrumFramer()
        var frames: [AnalysisFrame] = []
        var index = 0
        for size in [1, 7, 512, 333, 4096, 100_000] where index < signal.count {
            let end = min(signal.count, index + size)
            frames += chunked.append(Array(signal[index..<end]), time: 5 + Double(index) / 48_000)
            index = end
        }
        #expect(frames.count == whole.count)
        for (a, b) in zip(frames, whole) {
            #expect(abs(a.time - b.time) < 1e-9 && a.bands == b.bands && a.rms == b.rms && a.flux == b.flux)
        }
    }

    @Test func resetStartsAFreshWindow() {
        let framer = SpectrumFramer()
        _ = framer.append(Signal.noise(count: 3_000), time: 0)
        framer.reset()
        #expect(framer.append(Signal.noise(count: 2_000), time: 10).isEmpty)   // pencere dolmadı
        #expect(framer.append(Signal.noise(count: 100), time: 10.05).count == 1)
    }

    @Test func analysesTenSecondsQuickly() {
        let signal = Signal.noise(count: 480_000)
        let start = Date()
        let frames = SpectrumFramer().append(signal, time: 0)
        let elapsed = Date().timeIntervalSince(start)
        #expect(frames.count == 934)
        #if DEBUG
        let limit = 5.0
        #else
        let limit = 0.5
        #endif
        #expect(elapsed < limit, "10 sn ses \(elapsed) sn'de analiz edildi")
    }
}
