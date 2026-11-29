// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Spektral akıdan vuruş ve tempo (docs/trd.md §4.4).
///
/// 1. **Onset**: akının yerel tepesi (bir kare ileri bakış, ~11 ms gecikme), son 1,5 sn'nin ortalama + 1,5·std
///    eşiğinin üstünde.
/// 2. **Tempo**: son 6 sn'lik onset zarfının (akı − yerel ortalama, ≥ 0) otokorelasyonu, 0,5 sn'de bir;
///    L, 2L, 3L katlarının toplamı 70–180 BPM ızgarasında (0,5 BPM) taranır; 120 BPM çevresine hafif log-Gauss
///    ön eğilim yarı/çift tempo karışmasını azaltır.
/// 3. **Faz**: tempo bilinince vuruş **tahminle, gecikmesiz** yayınlanır; tolerans içinde gelen onset fazı
///    düzeltir (onset tahminden önce gelirse vuruş onset anında yayınlanır). Onset gelmeyen vuruşlar tahminle
///    sürer; 4 vuruş üst üste onaysız kalırsa faz bırakılır. Tempo yokken güçlü onset'ler vuruştur (≥ 0,3 sn arayla).
///
/// Tek kuyrukta kullanılır; halka arabellekler başta ayrılır.
public struct BeatTracker: Sendable {
    public static let minBPM: Double = 70
    public static let maxBPM: Double = 180
    static let thresholdWindow: TimeInterval = 1.5
    static let thresholdK: Float = 1.5
    /// Tempo bilinmiyorken bir onset'in tek başına vuruş sayılması için gereken eşik (ortalama + k·std).
    static let strongThresholdK: Float = 3
    /// Tempo kabulü için en düşük belirginlik (rastgele onset'lerden sahte tempo çıkmasın).
    static let minTempoStrength = 0.2
    /// Çift tempo, seçilenin bu oranı kadar güçlüyse tercih edilir (vurgulu 4'lükler yarı tempoyu kayırmasın).
    static let doubleTempoRatio = 0.7
    static let tempoWindow: TimeInterval = 6
    static let tempoInterval: TimeInterval = 0.5
    static let minOnsetsForTempo = 4
    static let maxMisses = 4
    static let preferredBPM: Double = 120
    static let priorWidth: Double = 1.0   // oktav cinsinden

    public private(set) var tempoBPM: Double?
    /// Tempo tepesinin belirginliği 0…1.
    public private(set) var tempoStrength: Double = 0

    private let frameRate: Double
    private let thresholdCount: Int
    private let tempoCount: Int
    private let tempoEvery: Int
    // Eşik için son akılar.
    private var fluxRing: [Float]
    private var fluxIndex = 0
    private var fluxFilled = 0
    private var fluxSum: Double = 0
    private var fluxSquares: Double = 0
    // Tempo için onset zarfı.
    private var envelope: [Float]
    private var envelopeIndex = 0
    private var envelopeFilled = 0
    private var framesSinceTempo = 0
    private var autocorrelation: [Double]
    // Tepe seçimi için son üç kare.
    private var previousFlux: Float = 0
    private var previousPreviousFlux: Float = 0
    private var previousTime: TimeInterval?
    private var previousThreshold: Float = .infinity
    private var previousStrongThreshold: Float = .infinity
    private var lastOnsetIsStrong = false
    // Faz.
    private var nextBeat: TimeInterval?
    private var lastEmitted: TimeInterval?
    private var lastEmittedConfirmed = true
    private var misses = 0
    private var onsetCount = 0

    public init(frameRate: Double = 48_000 / Double(FFTAnalyzer.hopSize)) {
        self.frameRate = frameRate
        thresholdCount = Int((Self.thresholdWindow * frameRate).rounded())
        tempoCount = Int((Self.tempoWindow * frameRate).rounded())
        tempoEvery = max(1, Int((Self.tempoInterval * frameRate).rounded()))
        fluxRing = [Float](repeating: 0, count: thresholdCount)
        envelope = [Float](repeating: 0, count: tempoCount)
        autocorrelation = [Double](repeating: 0, count: tempoCount)
    }

    /// Kareye `beat`, `beatConfidence`, `tempoBPM` yazar.
    public mutating func process(_ frame: inout AnalysisFrame) {
        let result = add(flux: frame.flux, time: frame.time)
        frame.beat = result.beat
        frame.beatConfidence = result.confidence
        frame.tempoBPM = tempoBPM.map { Float($0) }
    }

    /// Bir karenin akısını işler. Vuruş bu karede yayınlanmalıysa `beat` true.
    public mutating func add(flux rawFlux: Float, time: TimeInterval) -> (beat: Bool, confidence: Float) {
        let flux = rawFlux.isFinite ? max(0, rawFlux) : 0

        // Uyarlanabilir eşik (bu kare dahil edilmeden önceki pencereden).
        let mean = fluxFilled > 0 ? Float(fluxSum / Double(fluxFilled)) : 0
        let variance = fluxFilled > 0 ? max(0, Float(fluxSquares / Double(fluxFilled)) - mean * mean) : 0
        let threshold = max(mean + Self.thresholdK * variance.squareRoot(), 1e-4)
        let strongThreshold = max(mean + Self.strongThresholdK * variance.squareRoot(), 1e-4)

        // Önceki kare yerel tepe mi? (önceki-önceki < önceki ≥ şimdiki)
        var onset: TimeInterval?
        if let previousTime, previousFlux > previousPreviousFlux, previousFlux >= flux, previousFlux > previousThreshold {
            onset = previousTime
            lastOnsetIsStrong = previousFlux > previousStrongThreshold
        }

        // Onset zarfı (tempo için): yerel ortalamanın üstündeki kısım.
        envelope[envelopeIndex] = max(0, flux - mean)
        envelopeIndex = (envelopeIndex + 1) % tempoCount
        envelopeFilled = min(envelopeFilled + 1, tempoCount)

        // Eşik penceresini güncelle.
        if fluxFilled == thresholdCount {
            let old = Double(fluxRing[fluxIndex])
            fluxSum -= old
            fluxSquares -= old * old
        }
        fluxRing[fluxIndex] = flux
        fluxSum += Double(flux)
        fluxSquares += Double(flux) * Double(flux)
        fluxIndex = (fluxIndex + 1) % thresholdCount
        fluxFilled = min(fluxFilled + 1, thresholdCount)

        previousPreviousFlux = previousFlux
        previousFlux = flux
        previousTime = time
        previousThreshold = threshold
        previousStrongThreshold = strongThreshold

        if onset != nil { onsetCount += 1 }
        framesSinceTempo += 1
        if framesSinceTempo >= tempoEvery, envelopeFilled >= tempoCount / 2, onsetCount >= Self.minOnsetsForTempo {
            framesSinceTempo = 0
            estimateTempo()
        }
        return phase(onset: onset, now: time)
    }

    // MARK: Faz

    private mutating func phase(onset: TimeInterval?, now: TimeInterval) -> (beat: Bool, confidence: Float) {
        let strength = Float(tempoStrength)
        guard let bpm = tempoBPM else {
            // Tempo yok: yalnız güçlü onset'ler vuruş.
            if let onset, lastOnsetIsStrong, lastEmitted.map({ onset - $0 >= 0.3 }) ?? true {
                lastEmitted = onset
                lastEmittedConfirmed = true
                return (true, 0.5)
            }
            return (false, 0)
        }
        let period = 60 / bpm
        let tolerance = min(0.1, 0.25 * period)

        if let onset {
            if let lastEmitted, !lastEmittedConfirmed, abs(onset - lastEmitted) <= tolerance {
                // Tahminle yayınlanmış vuruşu onaylar: fazı düzelt, yeniden yayınlama.
                nextBeat = onset + period
                lastEmittedConfirmed = true
                misses = 0
            } else if let next = nextBeat, abs(onset - next) <= tolerance {
                // Tahminden önce (ya da tam üstünde) gelen onset: vuruşu şimdi yayınla.
                nextBeat = onset + period
                lastEmitted = onset
                lastEmittedConfirmed = true
                misses = 0
                return (true, max(0.3, strength))
            } else if nextBeat == nil, lastEmitted.map({ onset - $0 >= 0.3 }) ?? true {
                // Faz yok: bu onset ile başlat.
                nextBeat = onset + period
                lastEmitted = onset
                lastEmittedConfirmed = true
                misses = 0
                return (true, max(0.3, strength))
            }
        }

        if let next = nextBeat, now >= next {
            // Onset gelmeden tahmin anı: vuruşu tahminle yayınla.
            if !lastEmittedConfirmed { misses += 1 }
            if misses >= Self.maxMisses {
                nextBeat = nil
                misses = 0
                return (false, 0)
            }
            lastEmitted = next
            lastEmittedConfirmed = false
            nextBeat = next + period
            return (true, strength * 0.6)
        }
        return (false, 0)
    }

    // MARK: Tempo

    private mutating func estimateTempo() {
        let count = envelopeFilled
        // Zaman sıralı zarf: en eski → en yeni.
        let start = envelopeFilled < tempoCount ? 0 : envelopeIndex
        @inline(__always) func value(_ i: Int) -> Double { Double(envelope[(start + i) % tempoCount]) }
        var meanValue = 0.0
        for i in 0..<count { meanValue += value(i) }
        meanValue /= Double(count)

        let maxLag = min(count - 1, Int((60 / Self.minBPM * frameRate * 3).rounded(.up)) + 2)
        guard maxLag > 2 else { return }
        for lag in 0...maxLag {
            var sum = 0.0
            for i in 0..<(count - lag) { sum += (value(i) - meanValue) * (value(i + lag) - meanValue) }
            autocorrelation[lag] = sum / Double(count - lag)
        }
        let zero = autocorrelation[0]
        guard zero > 0 else { return }

        @inline(__always) func ac(_ lag: Double) -> Double {
            let lower = Int(lag), frac = lag - Double(lower)
            guard lower + 1 <= maxLag else { return 0 }
            return autocorrelation[lower] * (1 - frac) + autocorrelation[lower + 1] * frac
        }
        func raw(_ bpm: Double) -> Double {
            let lag = 60 / bpm * frameRate
            return (ac(lag) + ac(2 * lag) + ac(3 * lag)) / 3
        }
        var bestBPM = 0.0, bestScore = -Double.infinity, bestRaw = 0.0
        var bpm = Self.minBPM
        while bpm <= Self.maxBPM + 1e-9 {
            let value = raw(bpm)
            let octaves = log2(bpm / Self.preferredBPM) / Self.priorWidth
            let score = value * exp(-0.5 * octaves * octaves)
            if score > bestScore { bestScore = score; bestBPM = bpm; bestRaw = value }
            bpm += 0.5
        }
        // Yarı tempo düzeltmesi: çift tempo da güçlüyse (her vuruşta onset var) onu seç.
        if bestBPM * 2 <= Self.maxBPM + 1e-9 {
            var doubled = bestBPM * 2, doubledRaw = raw(doubled)
            for candidate in [doubled - 0.5, doubled + 0.5] where candidate <= Self.maxBPM + 1e-9 {
                let value = raw(candidate)
                if value > doubledRaw { doubled = candidate; doubledRaw = value }
            }
            if doubledRaw >= Self.doubleTempoRatio * bestRaw { bestBPM = doubled; bestRaw = doubledRaw }
        }
        let strength = min(max(bestRaw / zero, 0), 1)
        guard strength >= Self.minTempoStrength else { return }
        tempoStrength = strength
        if let current = tempoBPM, abs(current - bestBPM) <= 1 {
            tempoBPM = current * 0.7 + bestBPM * 0.3   // küçük dalgalanmayı yumuşat
        } else {
            tempoBPM = bestBPM
            nextBeat = nil   // tempo değişti: faz yeniden kurulsun
        }
    }

    public mutating func reset() { self = BeatTracker(frameRate: frameRate) }
}
