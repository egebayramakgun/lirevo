// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Lyrics
import Metal
import QuartzCore
import SwiftUI
import os

/// Söz stili (docs/backend_schema.md §4 `lyrics.style`).
public enum LyricsStyle: String, Sendable, CaseIterable {
    case visual
    case fisheye
    case ship
    /// Odak (M7S-T1): kelime yığını, `FocusStack`.
    case focus
    /// Kolaj (M7S-T2): aynı yığın, odak kelimesi kâğıt şeritte, `CollageStack`.
    case collage
    /// Takımyıldız (M7S-T3): kelimeler çizgiyle bağlı düğümler, `ConstellationLayout`.
    case constellation

    /// Metal ile çizilen stiller (`MetalLyricsView`). M8-T1'den beri hepsi (Visual da); SwiftUI `VisualLyricsView` Metal
    /// yoksa ve enstrümantal parçada yedek.
    public var isMetal: Bool { true }

    /// Bilinmeyen değerde `nil`. Eski `fisheyeVisual` (Fisheye + simgeler; kullanıcı kararı 2026-12-13 ile kaldırıldı,
    /// simgeler artık Kelime simgeleri ayarıyla her stilde) Fisheye olarak okunur.
    public init?(setting: String?) {
        if setting == "fisheyeVisual" { self = .fisheye; return }
        guard let setting, let style = LyricsStyle(rawValue: setting) else { return nil }
        self = style
    }
}

/// Fisheye'ın kesirli odak konumu (satır indeksi). Saf: aynı kare aynı konumu verir; kayma her karede yay eğrisinden
/// hesaplanır.
enum FisheyeScroll {
    /// ui_ux_brief §7.2: satır geçişi yay (response 0,45, damping 0,85).
    static let response = 0.45
    static let damping = 0.85
    /// Eğrinin bittiği sayılan süre (kalan < %0,1).
    static let settle = 1.2

    /// Kritik altı sönümlü yayın 0 → 1 basamak yanıtı.
    static func spring(_ elapsed: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        guard elapsed < settle else { return 1 }
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let omegaD = omega * (1 - damping * damping).squareRoot()
        return 1 - exp(-decay * elapsed) * (cos(omegaD * elapsed) + decay / omegaD * sin(omegaD * elapsed))
    }

    /// Odağın `index` satırına geçtiği an (`LyricsFrame.focusLineIndex` ile aynı kural): satır başlar ya da boşlukta
    /// sonraki satıra `leadIn` kalır (önceki satır bitmişse).
    static func focusStart(_ lines: [LyricLine], _ index: Int, leadIn: TimeInterval = 0.6) -> TimeInterval {
        let start = lines[index].start
        guard index > 0 else { return start - leadIn }
        return min(start, max(lines[index - 1].end, start - leadIn))
    }

    /// Ortaya gelecek kesirli satır; satır yoksa `nil`. Hareketi Azalt'ta kayma yok (doğrudan odak satırı).
    ///
    /// Her satır geçişi bir yay basamağıdır; yay doğrusal olduğundan süren geçişler toplanır. Satırlar yaydan hızlı
    /// değişince (< 1,2 sn) önceki geçiş bitmeden yenisi eklenir, konum sıçramaz.
    static func position(lines: [LyricLine], frame: LyricsFrame, reduceMotion: Bool) -> Double? {
        guard let focus = frame.focusLineIndex(), lines.indices.contains(focus) else { return nil }
        guard !reduceMotion else { return Double(focus) }
        var position = Double(focus)
        var index = focus
        while index > 0 {
            let elapsed = frame.time - focusStart(lines, index)
            if elapsed >= settle { break }
            position -= 1 - spring(elapsed)
            index -= 1
        }
        return position
    }

    /// Merkezden `distance` satır uzaktaki satırın ölçeği: merkez 1, uzakta 0,58.
    static func scale(_ distance: Double) -> Double {
        0.58 + 0.42 * exp(-distance * distance * 1.1)
    }

    /// Merkezden uzaklaştıkça solma; `visibleRadius` satırda sıfır.
    static func opacity(_ distance: Double) -> Double {
        max(0, 1 - abs(distance) / visibleRadius)
    }

    /// Merkezin iki yanında çizilen satır sayısı.
    static let visibleRadius = 3.5

    /// Çizilecek satırlar: konumun iki yanında `visibleRadius` içinde kalanlar (en çok 7–8).
    static func visibleRange(position: Double, count: Int) -> Range<Int> {
        let low = max(0, Int((position - visibleRadius).rounded(.up)))
        let high = min(count, Int((position + visibleRadius).rounded(.down)) + 1)
        return low < high ? low..<high : 0..<0
    }
}

/// Satırların dikey yerleşimi: her satır `FisheyeScroll.scale` ile ölçeklenmiş yüksekliği kadar yer kaplar, kesirli
/// `position` satırı dikey ortaya gelir.
enum FisheyeStack {
    /// Her satırın merkezinin görünüm ortasına göre dikey konumu. Komşu merkezler arası: iki satırın ölçekli yarı
    /// yükseklikleri + ölçekli boşluk.
    /// `scale`: merkezden uzaklığa göre satır ölçeği (Fisheye küçültür, Ship 1).
    static func centers(heights: [CGFloat], first: Int, position: Double, gap: CGFloat,
                        scale: (Double) -> Double = FisheyeScroll.scale) -> [CGFloat] {
        guard !heights.isEmpty else { return [] }
        let scales = heights.indices.map { CGFloat(scale(Double(first + $0) - position)) }
        var centers = [CGFloat](repeating: 0, count: heights.count)
        for i in 1..<max(heights.count, 1) {
            centers[i] = centers[i - 1] + (heights[i - 1] * scales[i - 1] + heights[i] * scales[i]) / 2
                + gap * (scales[i - 1] + scales[i]) / 2
        }
        // Kesirli konumdaki satırın merkezi: iki komşu merkez arasında doğrusal.
        let local = min(max(position - Double(first), 0), Double(heights.count - 1))
        let low = Int(local.rounded(.down)), high = min(low + 1, heights.count - 1)
        let fraction = CGFloat(local - Double(low))
        let anchor = centers[low] + (centers[high] - centers[low]) * fraction
        return centers.map { $0 - anchor }
    }
}

/// Metal ile çizilen söz stilleri (docs/ui_ux_brief.md §7.2):
/// - Fisheye (M5-T10): dikey yığın, merkezdeki satır büyük ve vurgulu, uzaklaştıkça küçülür ve solar; üstünde
///   dışbükey lens.
/// - Ship (M5-T11): satırlar 18° geriye eğik bir duvarda, duvar Y ekseninde ±6° / 20 sn sallanır; aktif kelime 1,06
///   ölçekli ve parıltılı, geçmiş kelimeler söz rengi %90, gelecekler ikincil renk %45, derinliğe göre solma.
///
/// `LyricsMetalRenderer` ile çizilir; SwiftUI `distortionEffect` yolu Sahne Modu'nda %25 CPU tutuyordu, hedef < %15
/// (docs/manual_tests/M5.md). Görünüm kendi ekran saatiyle (`displayLink`) kare üretir; SwiftUI gövdesi yalnız
/// girdiler değişince çalışır. Enstrümantal parçada üç nokta (Visual); Metal yoksa Visual stile düşer.
public struct MetalLyricsView: View {
    let style: LyricsStyle
    let timeline: LyricsTimeline
    let icons: LyricsIconSet?
    let colors: LyricsColors
    let appearance: LyricsAppearance
    let isPlaying: Bool
    let maxFramesPerSecond: Int
    let position: @MainActor () -> TimeInterval
    /// Uzun enstrümantal ara (`LyricsFrame.isInstrumentalBreak`): Metal görünümü söner ve durur, yerine üç nokta.
    /// Durum her karede değil, `breakPollInterval`'da bir okunur; gövde yalnız değişince yeniden kurulur.
    @State private var inBreak = false
    static let breakPollInterval: Duration = .milliseconds(200)

    public init(style: LyricsStyle, timeline: LyricsTimeline, icons: LyricsIconSet? = nil, colors: LyricsColors = .fallback,
                appearance: LyricsAppearance = LyricsAppearance(), isPlaying: Bool, maxFramesPerSecond: Int = 60,
                position: @escaping @MainActor () -> TimeInterval) {
        self.style = style
        self.timeline = timeline
        self.icons = icons
        self.colors = colors
        self.appearance = appearance
        self.isPlaying = isPlaying
        self.maxFramesPerSecond = maxFramesPerSecond
        self.position = position
    }

    public var body: some View {
        if timeline.document.isInstrumental || LyricsMetalView.sharedRenderer == nil {
            TimelineView(.animation(minimumInterval: 1 / Double(max(maxFramesPerSecond, 1)), paused: !isPlaying)) { _ in
                VisualLyricsView(lines: timeline.lines, frame: timeline.frame(at: position()),
                                 isInstrumental: timeline.document.isInstrumental, colors: colors, appearance: appearance)
            }
        } else {
            ZStack {
                LyricsMetalRepresentable(style: style, timeline: timeline, icons: icons, colors: colors, appearance: appearance,
                                         isPlaying: isPlaying && !inBreak, maxFramesPerSecond: maxFramesPerSecond, position: position)
                    .opacity(inBreak ? 0 : 1)
                    .accessibilityIdentifier("lyrics.\(style.rawValue)")
                if inBreak {
                    TimelineView(.animation(minimumInterval: 1 / Double(max(maxFramesPerSecond, 1)), paused: !isPlaying)) { _ in
                        InstrumentalBreakView(time: position(), colors: colors, appearance: appearance)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: inBreak)
            .task(id: timeline.document.trackID) {
                while !Task.isCancelled {
                    let now = timeline.frame(at: position()).isInstrumentalBreak
                    if now != inBreak { inBreak = now }
                    try? await Task.sleep(for: Self.breakPollInterval)
                }
            }
        }
    }
}

private struct LyricsMetalRepresentable: NSViewRepresentable {
    let style: LyricsStyle
    let timeline: LyricsTimeline
    let icons: LyricsIconSet?
    let colors: LyricsColors
    let appearance: LyricsAppearance
    let isPlaying: Bool
    let maxFramesPerSecond: Int
    let position: @MainActor () -> TimeInterval

    func makeNSView(context: Context) -> LyricsMetalView {
        LyricsMetalView(renderer: LyricsMetalView.sharedRenderer!)
    }

    func updateNSView(_ view: LyricsMetalView, context: Context) {
        view.update(style: style, timeline: timeline, icons: icons, colors: colors, appearance: appearance, isPlaying: isPlaying,
                    maxFramesPerSecond: maxFramesPerSecond, position: position)
    }

    static func dismantleNSView(_ view: LyricsMetalView, coordinator: ()) {
        view.stop()
    }
}

/// `CAMetalLayer` destekli görünüm: kendi ekran saatiyle (`NSView.displayLink`) çalarken kare üretir, durunca son kare
/// kalır. Kare hızı güç bütçesinden (`preferredFrameRateRange`).
public final class LyricsMetalView: NSView {
    /// Uygulama boyunca tek renderer (shader bir kez derlenir); Metal yoksa `nil`.
    @MainActor public static let sharedRenderer: LyricsMetalRenderer? = {
        do { return try LyricsMetalRenderer() } catch {
            Log.logger(.rendering).error("Fisheye Metal kurulamadı: \(String(describing: error), privacy: .public)")
            return nil
        }
    }()

    private let renderer: LyricsMetalRenderer
    private let metalLayer = CAMetalLayer()
    private var link: CADisplayLink?
    private var style = LyricsStyle.fisheye
    private var timeline: LyricsTimeline?
    private var icons: LyricsIconSet?
    private var colors = LyricsColors.fallback
    private var lyricsAppearance = LyricsAppearance()
    private var isPlaying = false
    private var maxFramesPerSecond = 60
    private var position: @MainActor () -> TimeInterval = { 0 }
    /// Üretilen kare sayısı (teşhis, ölçüm).
    public private(set) var frameCount = 0

    init(renderer: LyricsMetalRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = LyricsMetalRenderer.pixelFormat
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.maximumDrawableCount = 2
        layer = metalLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmaz") }

    override public func makeBackingLayer() -> CALayer { metalLayer }

    func update(style: LyricsStyle, timeline: LyricsTimeline, icons: LyricsIconSet?, colors: LyricsColors, appearance: LyricsAppearance, isPlaying: Bool,
                maxFramesPerSecond: Int, position: @escaping @MainActor () -> TimeInterval) {
        self.style = style
        self.timeline = timeline
        self.icons = icons
        self.colors = colors
        self.lyricsAppearance = appearance
        self.isPlaying = isPlaying
        self.maxFramesPerSecond = maxFramesPerSecond
        self.position = position
        updateLink()
        draw()                                  // girdiler değişti: duraklatılmışken de son kare güncellensin
    }

    func stop() {
        link?.invalidate()
        link = nil
        renderer.forget(layer: metalLayer)
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLink()
        updateDrawableSize()
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func updateDrawableSize() {
        let scale = backingScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
        draw()
    }

    private func updateLink() {
        let active = isPlaying && window != nil
        if active, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        guard let link else { return }
        link.isPaused = !active
        let fps = Float(max(maxFramesPerSecond, 1))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(fps, 24), maximum: fps, preferred: fps)
    }

    @objc private func tick(_ link: CADisplayLink) { draw() }

    private func draw() {
        guard let timeline, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        renderer.render(layer: metalLayer, style: style, timeline: timeline, time: position(), colors: colors, appearance: lyricsAppearance,
                        viewSize: bounds.size, scale: backingScale, icons: icons)
        frameCount += 1
    }
}
