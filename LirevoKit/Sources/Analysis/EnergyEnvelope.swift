// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Kısa (2 sn) ve uzun (8 sn) hareketli RMS ortalamasının oranı: "nakarat / yükseliş" algısı (docs/trd.md §4.4).
///
/// - Oran = kısa ortalama / uzun ortalama. Uzun pencerede `warmUp` (2 sn) kadar veri birikmeden ya da uzun
///   ortalama sessizlik düzeyindeyken oran 1'dir.
/// - `isRising` histerezislidir: oran `riseThreshold`'u (1,3) geçince açılır, `fallThreshold`'un (1,15) altına
///   inince kapanır; eşik çevresinde titremez.
/// - Kareler arasında `maxGap`'ten (0,5 sn) uzun boşluk (duraklatma, tap yeniden kurulumu) geçmişi sıfırlar.
///
/// Ortalamalar önceden ayrılmış halka arabelleklerle sabit sürede güncellenir (kare başına ayırma yok).
/// Tek kuyrukta kullanılır.
public struct EnergyEnvelope: Sendable {
    public static let shortWindow: TimeInterval = 2
    public static let longWindow: TimeInterval = 8
    public static let riseThreshold: Float = 1.3
    public static let fallThreshold: Float = 1.15
    public static let maxGap: TimeInterval = 0.5
    /// Bu RMS'in altındaki uzun ortalama sessizlik sayılır (≈ −60 dBFS).
    public static let silenceRMS: Float = 0.001

    public private(set) var ratio: Float = 1
    public private(set) var isRising = false

    private let shortCount: Int
    private let longCount: Int
    private let warmUpCount: Int
    private var ring: [Float]
    private var index = 0
    private var filled = 0
    private var shortSum: Double = 0
    private var longSum: Double = 0
    private var lastTime: TimeInterval?

    /// - Parameter frameRate: Saniyedeki kare sayısı (48 kHz / 512 ≈ 93,75).
    public init(frameRate: Double = 48_000 / Double(FFTAnalyzer.hopSize)) {
        shortCount = max(1, Int((Self.shortWindow * frameRate).rounded()))
        longCount = max(shortCount, Int((Self.longWindow * frameRate).rounded()))
        warmUpCount = shortCount
        ring = [Float](repeating: 0, count: longCount)
    }

    /// Bir karenin RMS'ini ekler ve güncel oranı döndürür.
    @discardableResult
    public mutating func add(rms: Float, time: TimeInterval) -> Float {
        if let lastTime, time - lastTime > Self.maxGap || time < lastTime { reset() }
        lastTime = time

        let value = max(0, rms.isFinite ? rms : 0)
        // Uzun pencere: halkadan en eski değer düşer.
        if filled == longCount { longSum -= Double(ring[index]) }
        // Kısa pencere: halkada `shortCount` önceki değer düşer.
        if filled >= shortCount {
            let old = (index - shortCount + longCount) % longCount
            shortSum -= Double(ring[old])
        }
        ring[index] = value
        longSum += Double(value)
        shortSum += Double(value)
        index = (index + 1) % longCount
        filled = min(filled + 1, longCount)

        let shortMean = shortSum / Double(min(filled, shortCount))
        let longMean = longSum / Double(filled)
        if filled < warmUpCount || longMean < Double(Self.silenceRMS) {
            ratio = 1
        } else {
            ratio = Float(max(0, shortMean) / longMean)
        }
        if isRising {
            if ratio < Self.fallThreshold { isRising = false }
        } else if ratio > Self.riseThreshold {
            isRising = true
        }
        return ratio
    }

    /// Kareye oranı yazar.
    public mutating func process(_ frame: inout AnalysisFrame) {
        frame.energyRatio = add(rms: frame.rms, time: frame.time)
    }

    public mutating func reset() {
        for i in ring.indices { ring[i] = 0 }
        index = 0
        filled = 0
        shortSum = 0
        longSum = 0
        lastTime = nil
        ratio = 1
        isRising = false
    }
}
