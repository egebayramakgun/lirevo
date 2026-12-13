// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Foundation
import Lyrics
import Palette
import Testing
@testable import SceneEngine

/// Testte değiştirilen konum (kapanış `@MainActor`, yakalanan değişken değiştirilemez).
@MainActor
final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

@MainActor
struct SceneEngineTests {
    /// `count` satır, 3 sn arayla, her satırda 4 kelime (sentetik).
    static func timeline(lines count: Int) -> LyricsTimeline {
        let lines = (0..<count).map { i -> LyricLine in
            let start = Double(i) * 3 + 1
            let words = (0..<4).map { j in
                LyricWord(text: "w\(j)", start: start + Double(j) * 0.6, end: start + Double(j) * 0.6 + 0.5, quality: .estimated)
            }
            return LyricLine(index: i, start: start, end: start + 2.5, text: "w0 w1 w2 w3", words: words)
        }
        return LyricsTimeline(document: LyricsDocument(trackID: "t", provider: .local, language: "en", isInstrumental: false,
                                                       lines: lines, quality: .estimated))
    }

    static func beat(_ t: Double) -> AnalysisFrame {
        AnalysisFrame(time: t, rms: 0.1, bands: [], flux: 0, beat: true, beatConfidence: 1)
    }

    /// Kare girdileri birleştirir: palet, kare hızı, konumdan söz durumu, analizden ışık nabzı.
    @Test func frameCombinesInputs() {
        let position = Box<Double?>(4.7)
        let engine = SceneEngine(position: { position.value })
        #expect(engine.frame(at: 1).lyrics == nil)                  // söz yok
        engine.timeline = Self.timeline(lines: 3)
        engine.palette = .fallback
        engine.maxFramesPerSecond = 30
        let frame = engine.frame(at: 2)
        #expect(frame.palette == .fallback && frame.maxFramesPerSecond == 30 && frame.position == 4.7)
        #expect(frame.lyrics?.lineIndex == 1 && frame.lyrics?.wordIndex == 1)
        position.value = nil
        #expect(engine.frame(at: 3).lyrics == nil)                  // konum yok

        engine.ingest(Self.beat(10))
        let pulsed = engine.frame(at: 10.05).rim
        #expect(pulsed.intensityScale > 1 && pulsed.glowScale > 1)
    }

    /// Aynı zamanla sorulursa aynı kare (birden çok ekran); konum yalnız bir kez okunur, ışık ilerlemez.
    /// Girdi değişince kare yeniden kurulur.
    @Test func sameTimeReturnsSameFrame() {
        let reads = Box(0)
        let engine = SceneEngine(position: { reads.value += 1; return 2.0 })
        engine.timeline = Self.timeline(lines: 2)
        let a = engine.frame(at: 5), b = engine.frame(at: 5)
        #expect(a == b && reads.value == 1)
        engine.palette = .fallback
        let c = engine.frame(at: 5)
        #expect(c.palette == .fallback && reads.value == 2 && c.rim == a.rim)
        #expect(engine.frame(at: 5.1).rim.flowTime > a.rim.flowTime)
    }

    /// M6-T2: söz ilerledikçe her yeni kelime bir kez ışığa iletilir (başlangıç anı host zamanına çevrilir); atlamada
    /// eski kelime nabız atmaz.
    @Test func wordOnsetsReachTheLight() {
        let position = Box(0.0)
        let engine = SceneEngine(position: { position.value })
        engine.motion.mode = .lyricReactive
        engine.timeline = Self.timeline(lines: 2)                   // satır 0 kelimeleri: 1,0 1,6 2,2 2,8
        var onsets: [Double] = []
        var t = 100.0
        position.value = 0.9
        while position.value < 3.0 {
            _ = engine.frame(at: t)
            if let onset = engine.motion.animator.lastWordOnset, onset != onsets.last { onsets.append(onset) }
            t += 1.0 / 60
            position.value += 1.0 / 60
        }
        // Dört kelime, 0,6 sn arayla (host zamanında da).
        #expect(onsets.count == 4)
        #expect(zip(onsets, onsets.dropFirst()).allSatisfy { abs($1 - $0 - 0.6) < 1e-6 })
        // Kelime 1 (1,6 sn) başladığında nabız 1,6 sn'ye karşılık gelen host anında.
        position.value = 1.0 + 0.6 + 0.1
        let fresh = SceneEngine(position: { position.value })
        fresh.motion.mode = .lyricReactive
        fresh.timeline = Self.timeline(lines: 2)
        _ = fresh.frame(at: 50)
        #expect(abs(fresh.motion.animator.wordPulse(at: 49.9 + RimAnimator.wordAttack) - 0.4) < 1e-6)
        // Atlama: kelimenin ortasına (0,4 sn eski) gelince nabız yok.
        position.value = 4.0 + 0.6 + 0.4
        _ = fresh.frame(at: 60)
        #expect(fresh.motion.animator.wordPulse(at: 60.01) == 0)
    }

    /// M6-T1 kabul ölçütü: kare başına ≤ 0,5 ms (400 satırlık söz, 94 Hz analiz, 60 fps; hata ayıklama derlemesinde).
    @Test func frameBudget() {
        let position = Box(0.0)
        let engine = SceneEngine(position: { position.value })
        engine.timeline = Self.timeline(lines: 400)
        engine.palette = .fallback
        let frames = 60 * 60
        var analysisTime = 0.0
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<frames {
                let t = Double(i) / 60
                while analysisTime <= t {
                    engine.ingest(AnalysisFrame(time: analysisTime, rms: 0.1, bands: [], flux: 0,
                                                beat: Int(analysisTime * 94) % 47 == 0, beatConfidence: 0.4, energyRatio: 1.1))
                    analysisTime += 1.0 / 94
                }
                position.value = t
                _ = engine.frame(at: t)
                _ = engine.frame(at: t)                              // ikinci ekran
            }
        }
        let perFrame = (Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds)) / Double(frames)
        print("SceneEngine: \(String(format: "%.2f", perFrame * 1e6)) µs/kare")
        #expect(perFrame < 0.0005)
    }
}
