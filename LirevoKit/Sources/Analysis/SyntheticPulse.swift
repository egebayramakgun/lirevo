// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Kelime başlangıçlarının kaynağı: `[from, to)` aralığındaki başlangıçların host zamanları (saniye, `HostTime`
/// tabanı). Söz zaman çizelgesi (M5) şarkı zamanını `PlaybackClock` ile host zamanına çevirerek sağlar.
public typealias WordOnsetSource = @Sendable (_ from: TimeInterval, _ to: TimeInterval) -> [TimeInterval]

/// Ses yokken (izin verilmedi, tap kurulamadı, sessizlik) ışık için yedek nabız (docs/trd.md §4.4):
/// sabit 0,5 Hz "nefes" dalgası + kelime başlangıçlarında vuruş. Ürettiği kareler `isSynthetic = true`.
public struct SyntheticPulse: Sendable {
    public static let breathFrequency = 0.5
    /// Nefes dalgasının RMS aralığı (sessiz ama görünür bir taban).
    public static let breathRange: ClosedRange<Float> = 0.08...0.22
    /// Kelime başlangıcında akı tepesi ve sönümü (ui_ux_brief §7.1: sönüm 280 ms).
    public static let onsetFlux: Float = 0.6
    public static let onsetDecay: TimeInterval = 0.28

    private var lastTime: TimeInterval?
    private var lastOnset: TimeInterval?

    public init() {}

    /// `time` anının sentetik karesi. `onsets`, son kareden bu yana (dahil değil → dahil) olan kelime başlangıçları.
    public mutating func frame(at time: TimeInterval, onsets: [TimeInterval]) -> AnalysisFrame {
        let previous = lastTime ?? time
        lastTime = time
        let newOnsets = onsets.filter { $0 > previous && $0 <= time } + (previous == time ? onsets.filter { $0 == time } : [])
        if let latest = newOnsets.max() { lastOnset = latest }

        // Nefes: 0,5 Hz sinüs, aralığa ölçekli.
        let phase = sin(2 * .pi * Self.breathFrequency * time) * 0.5 + 0.5
        let range = Self.breathRange
        var rms = range.lowerBound + Float(phase) * (range.upperBound - range.lowerBound)

        // Kelime nabzı: başlangıçta tepe, üstel sönüm.
        var pulse: Float = 0
        if let onset = lastOnset, time >= onset {
            pulse = Float(exp(-(time - onset) / Self.onsetDecay))
        }
        rms = min(1, rms + 0.2 * pulse)

        // Bantlar: hafif aşağı eğimli yumuşak spektrum, seviye rms'ten.
        let level = min(1, rms * 3)
        let bands = (0..<FFTAnalyzer.bandCount).map { i -> Float in
            level * (1 - Float(i) / Float(FFTAnalyzer.bandCount) * 0.6)
        }
        return AnalysisFrame(
            time: time, rms: rms, bands: bands, flux: newOnsets.isEmpty ? 0 : Self.onsetFlux,
            beat: !newOnsets.isEmpty, beatConfidence: newOnsets.isEmpty ? 0 : 0.4, tempoBPM: nil,
            energyRatio: 1, isSynthetic: true)
    }

    public mutating func reset() {
        lastTime = nil
        lastOnset = nil
    }
}
