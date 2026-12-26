// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Lyrics
import Testing
@testable import Rendering

/// M7S-T1: Odak stili — yığın yerleşimi (derinlik, solma, satır geçişi, Hareketi Azalt) ve Metal snapshot'ları.
@MainActor
struct FocusStackTests {
    static var lines: [LyricLine] { GPUSuites.VisualLyricsSnapshotTests.lines }

    @Test func styleSetting() {
        #expect(LyricsStyle(setting: "focus") == .focus && LyricsStyle.focus.isMetal)
        #expect(LyricsAppearance(fontSize: 44).contentHeight(for: .focus) > LyricsAppearance(fontSize: 44).contentHeight(for: .visual))
    }

    @Test func nothingBeforeFirstLine() {
        #expect(FocusStack.currentLine(Self.lines, time: 0.5) == nil)
        #expect(FocusStack.items(lines: Self.lines, time: 0.5, reduceMotion: false).isEmpty)
    }

    /// Satır, sonraki satırın ilk kelimesi başlayana kadar odakta kalır (aradaki boşlukta da).
    @Test func currentLineHoldsThroughGap() {
        #expect(FocusStack.currentLine(Self.lines, time: 1.0) == 0)
        #expect(FocusStack.currentLine(Self.lines, time: 4.6) == 0)
        #expect(FocusStack.currentLine(Self.lines, time: 5.0) == 1)
    }

    /// Yerleşmiş yığın: son başlayan kelime odakta (derinlik 0), öncekiler 1, 2, 3; arkadan öne sıralı.
    @Test func settledStack() {
        let items = FocusStack.items(lines: Self.lines, time: 7.1, reduceMotion: false)  // "sailing" (6,4) yerleşti
        #expect(items.map(\.word) == [0, 1, 2, 3])
        #expect(items.last!.word == 3 && abs(items.last!.depth) < 1e-9 && items.last!.punch == 1)
        let depths = items.map(\.depth)
        for (d, expected) in zip(depths, [3.0, 2.0, 1.0, 0.0]) { #expect(abs(d - expected) < 0.01) }
        #expect(items.map(\.opacity) == items.map(\.opacity).sorted())       // geride daha soluk
        #expect(items.allSatisfy { $0.motion == 0 })
    }

    /// Yeni kelime gelince: vuruş (> 1), hareket bulanıklığı, öncekiler kesirli derinlikte (yay ortası).
    @Test func newWordPunchesIn() {
        let items = FocusStack.items(lines: Self.lines, time: 6.45, reduceMotion: false)
        let focus = items.last!
        #expect(focus.word == 3 && focus.punch > 1 && focus.motion > 0)
        let previous = items.first { $0.word == 2 }!
        #expect(previous.depth > 0 && previous.depth < 1)
    }

    /// En fazla üç önceki kelime: dördüncüsü sönmüş (çizilmez).
    @Test func oldWordsFadeOut() {
        let items = FocusStack.items(lines: Self.lines, time: 7.5, reduceMotion: false)   // "out" odakta
        #expect(!items.contains { $0.word == 0 })
        #expect(FocusStack.opacity(4) == 0 && FocusStack.opacity(0) == 1)
        #expect(FocusStack.scale(1) < 0.7 && FocusStack.scale(3) < FocusStack.scale(2))
        #expect(FocusStack.rise(2) > FocusStack.rise(1) && FocusStack.rise(0) == 0)
    }

    /// Yeni satır başlayınca önceki satırın kelimeleri kısa sürede yukarı çıkıp söner; yeni kelime tek başına odakta.
    @Test func previousLineExits() {
        let during = FocusStack.items(lines: Self.lines, time: 9.1, reduceMotion: false)
        #expect(during.contains { $0.line == 1 } && during.last!.line == 2 && during.last!.word == 0)
        #expect(during.filter { $0.line == 1 }.allSatisfy { $0.opacity < 0.8 })
        let after = FocusStack.items(lines: Self.lines, time: 9.5, reduceMotion: false)
        #expect(after.map(\.line) == [2])
    }

    /// Hareketi Azalt: tam sayı derinlik, vuruş ve bulanıklık yok, yalnız önceki iki kelime; yeni kelime 240 ms'de belirir.
    @Test func reduceMotion() {
        let items = FocusStack.items(lines: Self.lines, time: 7.5, reduceMotion: true)
        #expect(items.map(\.depth) == [2, 1, 0])
        #expect(items.allSatisfy { $0.punch == 1 && $0.motion == 0 })
        let appearing = FocusStack.items(lines: Self.lines, time: 7.32, reduceMotion: true).last!
        #expect(appearing.word == 4 && appearing.opacity > 0.4 && appearing.opacity < 0.6)
    }

    /// Kelimeler eksenin sırayla iki yanına; aynı kelime her zaman aynı yere (geri sarmada aynı görüntü).
    @Test func sideIsDeterministicAndAlternates() {
        #expect(FocusStack.side(line: 1, word: 2) == FocusStack.side(line: 1, word: 2))
        #expect(FocusStack.side(line: 1, word: 2) < 0 && FocusStack.side(line: 1, word: 3) > 0)
        #expect((0..<20).allSatisfy { abs(FocusStack.side(line: 3, word: $0)) >= 0.55 && abs(FocusStack.side(line: 3, word: $0)) <= 1 })
        #expect(FocusStack.items(lines: Self.lines, time: 6.45, reduceMotion: false)
                == FocusStack.items(lines: Self.lines, time: 6.45, reduceMotion: false))
    }

    /// Yay birikir: kelimeler yaydan hızlı gelse de derinlik sıçramaz (arka arkaya kareler yakın).
    @Test func depthIsContinuous() {
        var previous: [Int: Double] = [:]
        for step in 0..<120 {
            let t = 12.2 + Double(step) / 120 * 1.4
            for item in FocusStack.items(lines: Self.lines, time: t, reduceMotion: false) where item.line == 3 {
                if let last = previous[item.word] { #expect(abs(item.depth - last) < 0.25, "t=\(t) kelime \(item.word)") }
                previous[item.word] = item.depth
            }
        }
    }
}

extension GPUSuites {
@MainActor
@Suite(.serialized) struct FocusSnapshotTests {
    let snapshots = GPUSuites.VisualLyricsSnapshotTests()
    static let size = CGSize(width: 900, height: 400)

    func focus(at time: TimeInterval, reduceMotion: Bool = false, icons: LyricsIconSet? = nil) throws -> CGImage {
        let renderer = try LyricsMetalRenderer()
        let image = renderer.renderImage(style: .focus, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline, time: time,
                                         colors: GPUSuites.VisualLyricsSnapshotTests.colors,
                                         appearance: LyricsAppearance(fontSize: 36, maxWidth: 760, reduceMotion: reduceMotion),
                                         size: Self.size, scale: 1, background: SIMD3(0.35, 0.42, 0.5), icons: icons)
        return try #require(image)
    }

    /// Yerleşmiş yığın: "sailing" odakta vurgu renginde, "are", "ships", "Paper" yukarıda küçülüp bulanıklaşıyor.
    @Test func settled() throws { try snapshots.assertSnapshot(try focus(at: 7.1), "focus-settled") }
    /// Yeni kelime ("sailing") vuruşta: büyük ve radyal bulanık, öncekiler yukarı kayarken dikey bulanık.
    @Test func punchIn() throws { try snapshots.assertSnapshot(try focus(at: 6.45), "focus-punch") }
    /// Satır geçişi: önceki satır yukarı çıkıp sönüyor, "Following" tek başına odakta.
    @Test func lineChange() throws { try snapshots.assertSnapshot(try focus(at: 9.12), "focus-line-change") }
    /// Hareketi Azalt: önceki iki kelime, bulanıklık hareketsiz.
    @Test func reduceMotion() throws { try snapshots.assertSnapshot(try focus(at: 7.5, reduceMotion: true), "focus-reduce-motion") }
    /// Simgeler: "ships" simgesi kelimenin sağında, kelimeyle küçülmüş.
    @Test func icons() throws {
        try snapshots.assertSnapshot(try focus(at: 7.1, icons: GPUSuites.FisheyeSnapshotTests.icons), "focus-icons")
    }

    /// Kelimesiz satır (senkronsuz söz): Odak yerine sade kayan satırlar çizilir, boş kalmaz.
    @Test func unsyncedFallsBackToLines() throws {
        let lines = [LyricLine(index: 0, start: 0, end: 4, text: "Kağıttan gemiler yola çıkar", words: []),
                     LyricLine(index: 1, start: 4, end: 8, text: "Paper ships are sailing out", words: [])]
        let timeline = LyricsTimeline(document: LyricsDocument(trackID: "u", provider: .local, language: "tr", isInstrumental: false,
                                                               lines: lines, quality: .estimated))
        let renderer = try LyricsMetalRenderer()
        let image = try #require(renderer.renderImage(style: .focus, timeline: timeline, time: 2, colors: .fallback,
                                                      appearance: LyricsAppearance(fontSize: 36, maxWidth: 760),
                                                      size: Self.size, background: SIMD3(0, 0, 0)))
        let data = try #require(image.dataProvider?.data as Data?)
        #expect(data.enumerated().contains { $0.offset % 4 == 0 && $0.element > 128 })
    }

    /// Kare başına GPU süresi < 2 ms, Sahne Modu boyutunda (2x), geçiş anlarında (bulanıklık örneklemesi dahil).
    @Test(.realGPU) func gpuTimeAtStageSize() throws {
        let renderer = try LyricsMetalRenderer()
        let size = CGSize(width: 1728, height: 1117)
        let appearance = LyricsAppearance(fontSize: size.height * 0.07, maxWidth: size.width * 0.7, scrimOpacity: 0.35)
        var times: [Double] = []
        for i in 0..<30 {
            let result = try #require(renderer.renderTexture(style: .focus, timeline: GPUSuites.VisualLyricsSnapshotTests.timeline,
                                                             time: 5.6 + Double(i) * 0.05, colors: .fallback,
                                                             appearance: appearance, size: size, scale: 2))
            if i >= 5 { times.append(result.gpuSeconds) }
        }
        let median = times.sorted()[times.count / 2]
        #expect(median < 0.002, "GPU medyanı \(median * 1000) ms")
    }
}
}

/// M8-T1: boş kare atlama — imza oturmuş durumda sabit, geçişte ve dolguda değişir; Ship sallanması her kare çizilir.
@MainActor
struct FrameSignatureTests {
    static var timeline: LyricsTimeline { GPUSuites.VisualLyricsSnapshotTests.timeline }

    func sig(_ style: LyricsStyle, _ t: TimeInterval, reduceMotion: Bool = false) -> Int? {
        LyricsMetalRenderer.frameSignature(style: style, timeline: Self.timeline, time: t, colors: .fallback,
                                           appearance: LyricsAppearance(fontSize: 36, reduceMotion: reduceMotion),
                                           viewSize: CGSize(width: 900, height: 400), scale: 2, icons: nil)
    }

    @Test func settledWordStylesAreStable() {
        for style in [LyricsStyle.focus, .collage, .constellation] {
            // "out" 7,2'de başlar; yaylar ve simge pop'u ~1 sn'de oturur (8,2). Satır 2 9'da: 8,25 ve 8,35 aynı.
            #expect(sig(style, 8.25) == sig(style, 8.35), "\(style)")
            #expect(sig(style, 7.25) != sig(style, 7.3), "\(style) geçişte değişmeli")
        }
    }

    @Test func fisheyeStableBetweenWordsOnly() {
        #expect(sig(.fisheye, 6.45) != sig(.fisheye, 6.5))       // "sailing" dolarken
        #expect(sig(.fisheye, 8.25) == sig(.fisheye, 8.35))      // satır 1 bitti (8,0), sonraki satıra kayma 8,4'te başlar
        #expect(sig(.fisheye, 8.45) != sig(.fisheye, 8.5))       // kayma sürüyor
    }

    @Test func shipAlwaysDrawsUnlessReduceMotion() {
        #expect(sig(.ship, 8) == nil)
        #expect(sig(.visual, 8.25) == sig(.visual, 8.35) && sig(.visual, 6.45) != sig(.visual, 6.5))   // Visual Metal (M8-T1)
        #expect(sig(.ship, 8.25, reduceMotion: true) == sig(.ship, 8.35, reduceMotion: true))
    }

    @Test func inputsChangeSignature() {
        let a = sig(.focus, 8.5)
        let b = LyricsMetalRenderer.frameSignature(style: .focus, timeline: Self.timeline, time: 8.5, colors: .fallback,
                                                   appearance: LyricsAppearance(fontSize: 40), viewSize: CGSize(width: 900, height: 400),
                                                   scale: 2, icons: nil)
        #expect(a != b)
    }
}

/// M8-T1: Visual stil `.equatable()` anahtarı — kelimeler arası boşlukta sabit, dolgu sürerken değişir.
@MainActor
struct VisualRenderKeyTests {
    func key(_ t: TimeInterval) -> VisualLyricsView.RenderKey {
        let tl = GPUSuites.VisualLyricsSnapshotTests.timeline
        return VisualLyricsView(lines: tl.lines, frame: tl.frame(at: t)).renderKey
    }

    @Test func stableBetweenWordsChangesDuringFill() {
        #expect(key(8.25) == key(8.35))
        #expect(key(6.45) != key(6.5))
        #expect(key(4.3) != key(5.05))
    }
}
