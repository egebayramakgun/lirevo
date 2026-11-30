// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Metal
import QuartzCore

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
/// yönetimi M4-T7'de `FrameClock`/`PowerGovernor` ile).
@MainActor
public final class RimLightScreen {
    public struct Piece {
        /// Ekrana göre çerçeve (AppKit koordinatları: sol alt başlangıç, y yukarı).
        public let frame: CGRect
        public let view: NSView
    }

    public let geometry: RimGeometry
    public let pieces: [Piece]
    public var params: RimParams
    public private(set) var isActive = false

    private let renderer: RimLightRenderer
    private let scale: Double
    private let layers: [(strip: RimStrip, layer: CAMetalLayer)]
    private var link: CADisplayLink?
    private let clock: () -> Double

    public init(screen: NSScreen, renderer: RimLightRenderer, params: RimParams,
                clock: @escaping () -> Double = { HostTime.seconds(from: 0, to: HostTime.now()) }) {
        self.renderer = renderer
        self.params = params
        self.clock = clock
        scale = Double(screen.backingScaleFactor)
        let size = screen.frame.size
        geometry = RimGeometry(screenSize: size, cornerRadius: Self.cornerRadius(for: screen), params: params, notch: Self.notch(for: screen))
        var pieces: [Piece] = []
        var layers: [(RimStrip, CAMetalLayer)] = []
        for strip in geometry.strips {
            // Ekran koordinatı (y aşağı) → AppKit (y yukarı), ekrana göre.
            let frame = CGRect(x: strip.rect.minX, y: size.height - strip.rect.maxY, width: strip.rect.width, height: strip.rect.height)
            let view = MetalStripView(frame: CGRect(origin: .zero, size: frame.size), device: renderer.device, scale: screen.backingScaleFactor)
            pieces.append(Piece(frame: frame, view: view))
            layers.append((strip, view.metalLayer))
        }
        self.pieces = pieces
        self.layers = layers
    }

    /// Ekranın notch'u (y aşağı, pt); yoksa `nil` (M4-T3).
    public static func notch(for screen: NSScreen) -> CGRect? {
        NotchGeometry.rect(
            screenSize: screen.frame.size, safeAreaTop: screen.safeAreaInsets.top,
            leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea)
    }

    /// Dahili ekranın yaklaşık köşe yarıçapı; harici ekranlarda 0 (docs/ui_ux_brief.md §7.1).
    public static func cornerRadius(for screen: NSScreen) -> Double {
        guard let id = screen.displayIDValue, CGDisplayIsBuiltin(id) != 0 else { return 0 }
        return 10
    }

    /// Görünürken çizer; görünmezken ekran saatini durdurur.
    public func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            guard let first = pieces.first?.view else { return }
            let link = first.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            draw()
        } else {
            link?.invalidate()
            link = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) { draw() }

    public func draw() {
        renderer.render(layers: layers, geometry: geometry, params: params, scale: scale, time: clock())
    }

    public func invalidate() { setActive(false) }
}

extension NSScreen {
    var displayIDValue: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
