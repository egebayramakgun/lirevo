// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Lyrics
import Palette

/// Bir karede tüm sunum hedeflerinin okuyacağı durum (docs/trd.md §4.5).
///
/// `RimParams` (kalınlık, glow) `Rendering`'de, sahne modeli (M6-T3) gelince oraya taşınır; burada ışığın dinamik
/// kısmı (`RimDynamics`) ve renkler vardır. Kart parametreleri M7'de eklenir.
public struct SceneFrame: Sendable, Equatable {
    /// Kare zamanı (host saniyesi; `AnalysisFrame.time` ile aynı taban).
    public var time: Double
    /// Söz zaman çizelgesi konumu (parça ofseti dahil); konum kaynağı yoksa `nil`.
    public var position: Double?
    public var palette: ResolvedPalette?
    public var rim: RimDynamics
    /// Gösterilen parçanın söz durumu; söz yoksa `nil`.
    public var lyrics: LyricsFrame?
    /// Güç bütçesinin kare hızı.
    public var maxFramesPerSecond: Int
}

/// Girdileri birleştirip kare başına `SceneFrame` üretir (M6-T1, docs/trd.md §4.5). Ana iş parçacığında; kare
/// başına bütçe ≤ 0,5 ms (`SceneEngineTests.frameBudget`).
///
/// - Girdiler: analiz kareleri (`ingest`), palet, söz zaman çizelgesi, çalma konumu (kapanış), kare hızı.
///   Görünürlük (`VisibilityState`) M6-T5'te eklenir.
/// - Işık dinamikleri paylaşılan `RimMotion`'dan; aynı zamanla tekrar sorulursa durum ilerlemez, aynı kare döner
///   (birden çok ekran aynı karede sorar).
/// - Söz konumu her karede bir kez okunur.
@MainActor
public final class SceneEngine {
    public let motion: RimMotion
    public var palette: ResolvedPalette? { didSet { invalidate() } }
    /// Gösterilen parçanın sözleri (`LyricsReady`); parça değişince `nil`.
    public var timeline: LyricsTimeline? { didSet { invalidate() } }
    public var maxFramesPerSecond = 60 { didSet { invalidate() } }
    /// Söz zaman çizelgesi konumu (`PlaybackClock.reading().lyricsPosition`); `nil` döndürürse konum yok.
    public var position: @MainActor () -> Double?

    private var last: SceneFrame?

    public init(motion: RimMotion = RimMotion(), position: @escaping @MainActor () -> Double? = { nil }) {
        self.motion = motion
        self.position = position
    }

    public func ingest(_ frame: AnalysisFrame) { motion.ingest(frame) }

    /// `time` anının karesi. Aynı zaman yeniden sorulursa önceki kare döner (girdi değişmediyse).
    public func frame(at time: Double) -> SceneFrame {
        if let last, last.time == time { return last }
        let position = position()
        let frame = SceneFrame(
            time: time, position: position, palette: palette, rim: motion.dynamics(at: time),
            lyrics: position.flatMap { p in timeline.map { $0.frame(at: p) } },
            maxFramesPerSecond: maxFramesPerSecond)
        last = frame
        return frame
    }

    /// Girdi değişti: aynı zamanla sorulsa da kare yeniden kurulur (ışık durumu yine ilerlemez).
    private func invalidate() { last = nil }
}

/// `SceneEngine` modülünün ad alanı (modül grafiği testi).
public enum SceneEngineModule {
    public static let name = "SceneEngine"
}
