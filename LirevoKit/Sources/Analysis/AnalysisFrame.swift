// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// Bir analiz karesi (docs/backend_schema.md §5). 48 kHz'te 512 örnekte bir (~94 Hz) üretilir.
public struct AnalysisFrame: Sendable, Equatable {
    /// Pencere merkezinin host zamanı (saniye, `HostTime` tabanı); sentetik karelerde üretim anı.
    public var time: TimeInterval
    /// Pencerenin RMS'i (doğrusal, 0…1).
    public var rms: Float
    /// 32 log-ölçekli bant, 0…1 (`SpectrumScale`).
    public var bands: [Float]
    /// Spektral akı: log büyüklükteki pozitif değişimin kutu başına ortalaması (≥ 0).
    public var flux: Float
    public var beat: Bool
    public var beatConfidence: Float
    public var tempoBPM: Float?
    /// Kısa / uzun enerji penceresi oranı (EnergyEnvelope); bilinmiyorsa 1.
    public var energyRatio: Float
    /// SyntheticPulse üretimi mi (ses yok/izin yok).
    public var isSynthetic: Bool

    public init(
        time: TimeInterval, rms: Float, bands: [Float], flux: Float, beat: Bool = false, beatConfidence: Float = 0,
        tempoBPM: Float? = nil, energyRatio: Float = 1, isSynthetic: Bool = false
    ) {
        self.time = time
        self.rms = rms
        self.bands = bands
        self.flux = flux
        self.beat = beat
        self.beatConfidence = beatConfidence
        self.tempoBPM = tempoBPM
        self.energyRatio = energyRatio
        self.isSynthetic = isSynthetic
    }
}

extension AnalysisFrame: BusEvent {
    /// ~94 Hz yayınlanır; yavaş tüketici yalnız en yeni kareleri görsün.
    public static var bufferLimit: Int { 8 }
}
