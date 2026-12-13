// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Metal
import QuartzCore
import SceneEngine

/// Bir şerit penceresinin içeriği: saydam `CAMetalLayer`.
public final class MetalStripView: NSView {
    public let metalLayer = CAMetalLayer()

    public init(frame: NSRect, device: MTLDevice, scale: CGFloat) {
        super.init(frame: frame)
        wantsLayer = true
        metalLayer.device = device
        metalLayer.pixelFormat = RimLightRenderer.pixelFormat
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: frame.width * scale, height: frame.height * scale)
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.maximumDrawableCount = 2
        layer = metalLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmaz") }

    override public func makeBackingLayer() -> CALayer { metalLayer }
}

/// Bir ekranın çerçeve ışığı: dört şerit görünüm, ekranın kendi `displayLink`'iyle çizim (M4-T2; güç ve kare hızı
/// yönetimi M4-T7'de `FrameClock`/`PowerGovernor` ile). Animasyon `RimMotion`'dan (M4-T4); sürekli olmayan modda
/// (`idle`) ekran saati durur, yalnız parametre değişince bir kare çizilir.
@MainActor
public final class RimLightScreen {
    public struct Piece {
        /// Ekrana göre çerçeve (AppKit koordinatları: sol alt başlangıç, y yukarı).
        public let frame: CGRect
        public let view: NSView
    }

    public let geometry: RimGeometry
    public let pieces: [Piece]
    public var params: RimParams {
        didSet { if isActive, params != oldValue, link == nil { draw() } }
    }
    public private(set) var isActive = false
    /// Çizilen kare sayısı (teşhis ve testler).
    public private(set) var frameCount = 0
    /// Kare saatinin (FrameClock) en yüksek hızı; güç bütçesinden (M4-T7). Ekran daha hızlıysa sistem kareleri
    /// bu hıza indirir (`preferredFrameRateRange`).
    public var maxFramesPerSecond = 60 {
        didSet { if oldValue != maxFramesPerSecond { link.map(applyFrameRate) } }
    }

    private let renderer: RimLightRenderer
    private let scale: Double
    private let layers: [(strip: RimStrip, layer: CAMetalLayer)]
    private var link: CADisplayLink?
    private let clock: () -> Double
    private let scene: SceneEngine?
    private var motion: RimMotion? { scene?.motion }

    public let screen: ScreenDescriptor

    public init(screen: ScreenDescriptor, renderer: RimLightRenderer, params: RimParams, scene: SceneEngine? = nil,
                clock: @escaping () -> Double = { HostTime.seconds(from: 0, to: HostTime.now()) }) {
        self.renderer = renderer
        self.scene = scene
        self.params = params
        self.clock = clock
        self.screen = screen
        scale = screen.backingScale
        let size = screen.frame.size
        geometry = RimGeometry(screenSize: size, cornerRadius: Self.cornerRadius(for: screen), params: params)
        var pieces: [Piece] = []
        var layers: [(RimStrip, CAMetalLayer)] = []
        for strip in geometry.strips {
            // Ekran koordinatı (y aşağı) → AppKit (y yukarı), ekrana göre.
            let frame = CGRect(x: strip.rect.minX, y: size.height - strip.rect.maxY, width: strip.rect.width, height: strip.rect.height)
            let view = MetalStripView(frame: CGRect(origin: .zero, size: frame.size), device: renderer.device, scale: CGFloat(screen.backingScale))
            pieces.append(Piece(frame: frame, view: view))
            layers.append((strip, view.metalLayer))
        }
        self.pieces = pieces
        self.layers = layers
    }

    /// Dahili ekranın yaklaşık köşe yarıçapı; harici ekranlarda 0 (docs/ui_ux_brief.md §7.1).
    public static func cornerRadius(for screen: ScreenDescriptor) -> Double {
        screen.isBuiltin ? 10 : 0
    }

    /// Görünürken çizer; görünmezken ekran saatini durdurur.
    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        updateLink()
        if active { draw() }
    }

    /// Animasyon modu değişince: sürekliyse ekran saatini başlatır, değilse durdurup son kareyi çizer.
    public func motionChanged() {
        updateLink()
        if isActive { draw() }
    }

    /// Ekran saati var mı (testler).
    public var isTicking: Bool { link != nil }

    private func updateLink() {
        let wantsLink = isActive && (motion?.isContinuous ?? true)
        if wantsLink, link == nil, let first = pieces.first?.view {
            let link = first.displayLink(target: self, selector: #selector(tick(_:)))
            applyFrameRate(to: link)
            link.add(to: .main, forMode: .common)
            self.link = link
        } else if !wantsLink, let link {
            link.invalidate()
            self.link = nil
        }
    }

    private func applyFrameRate(to link: CADisplayLink) {
        let fps = Float(max(maxFramesPerSecond, 1))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(fps, 24), maximum: fps, preferred: fps)
    }

    /// Ekran saatinin istenen en yüksek hızı (testler).
    public var requestedFrameRate: Float? { link?.preferredFrameRateRange.maximum }

    @objc private func tick(_ link: CADisplayLink) { draw() }

    public func draw() {
        let now = clock()
        let dynamics = scene?.frame(at: now).rim ?? RimDynamics(intensityScale: 1, glowScale: 1, flowTime: now, isContinuous: true)
        renderer.render(layers: layers, geometry: geometry, params: params, scale: scale, time: dynamics.flowTime,
                        dynamics: dynamics)
        frameCount += 1
    }

    public func invalidate() { setActive(false) }
}
