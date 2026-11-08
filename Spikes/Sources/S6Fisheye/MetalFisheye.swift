// SPDX-License-Identifier: GPL-3.0-or-later
//
// B) Saf Metal yolu: satırlar bir kez CoreText ile R8 atlasa çizilir; her karede tek geçişte
// lens + atlas örnekleme + renklendirme. GPU süresi komut arabelleği zaman damgalarından,
// gerçek sunum aralıkları drawable `presentedTime`'dan ölçülür.

import AppKit
import CoreText
import Metal
import MetalKit
import os
import SpikeSupport

struct FisheyeUniforms {
    var viewSize: SIMD2<Float>
    var atlasSize: SIMD2<Float>
    var textOrigin: SIMD2<Float>
    var scroll: Float
    var lineHeight: Float
    var radius: Float
    var power: Float
    var activeLine: Float
    var fillX: Float
    var transparent: Float
    var background: SIMD4<Float>
    var lyric: SIMD4<Float>
    var highlight: SIMD4<Float>
    var secondary: SIMD4<Float>
}

/// GPU/sunum ölçümleri; tamamlanma işleyicileri başka iş parçacıklarında çalışır.
final class FrameSamples: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (gpu: [Double](), presented: [Double](), encode: [Double]()))
    func gpu(_ v: Double) { state.withLock { $0.gpu.append(v) } }
    func presented(_ v: Double) { state.withLock { $0.presented.append(v) } }
    func encode(_ v: Double) { state.withLock { $0.encode.append(v) } }
    var snapshot: (gpu: [Double], presented: [Double], encode: [Double]) { state.withLock { $0 } }
}

@MainActor
final class MetalFisheye: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let atlas: MTLTexture
    let lineStarts: [Float]
    let lineWidths: [Float]
    let lineHeight: Float
    let atlasWidth: Float
    let transparent: Bool
    let start = now()
    let samples = FrameSamples()
    var spring: Spring
    var lastTime = now()

    init(view: MTKView, library: MTLLibrary, transparent: Bool) throws {
        guard let device = view.device, let queue = device.makeCommandQueue() else { throw SpikeError("Metal aygıtı yok") }
        self.device = device
        self.queue = queue
        self.transparent = transparent

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "fisheyeVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "fisheyeFragment")
        descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

        // Atlas: Sahne Modu ölçüleri piksel cinsinden.
        let size = view.drawableSize
        let fontPx = size.height * SceneSpec.fontFraction
        let lh = fontPx * SceneSpec.lineSpacing
        let width = Int(size.width * SceneSpec.widthFraction)
        let lines = SyntheticLyrics.lines
        let height = Int(lh * Double(lines.count))
        let font = CTFontCreateUIFontForLanguage(.system, fontPx, nil)!
        let semibold = CTFontCreateCopyWithSymbolicTraits(font, fontPx, nil, .traitBold, .traitBold) ?? font

        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw SpikeError("CGContext yok") }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.setAllowsFontSmoothing(false)
        var starts: [Float] = [], widths: [Float] = []
        for (i, text) in lines.enumerated() {
            let attr = NSAttributedString(string: text, attributes: [.font: semibold, .foregroundColor: NSColor.white])
            let line = CTLineCreateWithAttributedString(attr)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            let x = max(0, (Double(width) - w) / 2)
            // CG'nin y ekseni yukarı; atlas satırı i, üstten i×lh.
            let baseline = Double(height) - (Double(i) * lh + lh * 0.5 + fontPx * 0.35)
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, ctx)
            starts.append(Float(x)); widths.append(Float(w))
        }
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        texDesc.usage = .shaderRead
        // private: GPU'ya özel döşemeli (twiddled) düzen; atlas bir kez yüklenir.
        texDesc.storageMode = .private
        guard let texture = device.makeTexture(descriptor: texDesc), let data = ctx.data,
              let staging = device.makeBuffer(bytes: data, length: width * height, options: .storageModeShared),
              let upload = queue.makeCommandBuffer(), let blit = upload.makeBlitCommandEncoder()
        else { throw SpikeError("Atlas dokusu yok") }
        // CGContext belleği üstten alta satır sırasında; Metal doku da (0,0) sol üst.
        blit.copy(from: staging, sourceOffset: 0, sourceBytesPerRow: width, sourceBytesPerImage: width * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()
        upload.commit()
        upload.waitUntilCompleted()
        atlas = texture
        lineStarts = starts
        lineWidths = widths
        lineHeight = Float(lh)
        atlasWidth = Float(width)
        spring = Spring(value: lh * 0.5)
        super.init()
        log(String(format: "Metal: atlas %d×%d (%.1f MB), yazı %.0f px", width, height, Double(width * height) / 1_048_576, fontPx))
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let encodeStart = now()
        let t = encodeStart - start
        let dt = encodeStart - lastTime
        lastTime = encodeStart
        let lines = SyntheticLyrics.lines
        let pos = SceneSpec.position(at: t, lineCount: lines.count)
        spring.step(toward: (Double(pos.line) + 0.5) * Double(lineHeight), dt: min(dt, 0.1))
        if pos.line == 0 && spring.value > Double(lineHeight) * 2 { spring = Spring(value: Double(lineHeight) * 0.5) }

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let size = view.drawableSize
        var u = FisheyeUniforms(
            viewSize: SIMD2(Float(size.width), Float(size.height)),
            atlasSize: SIMD2(Float(atlas.width), Float(atlas.height)),
            textOrigin: SIMD2((Float(size.width) - atlasWidth) / 2, 0),
            scroll: Float(spring.value),
            lineHeight: lineHeight,
            radius: Float(size.height * SceneSpec.lensRadiusFraction),
            power: Float(SceneSpec.lensPower),
            activeLine: Float(pos.line),
            fillX: lineStarts[pos.line] + lineWidths[pos.line] * Float(pos.progress),
            transparent: transparent ? 1 : 0,
            background: SceneSpec.background.simd, lyric: SceneSpec.lyric.simd,
            highlight: SceneSpec.highlight.simd, secondary: SceneSpec.secondary.simd)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<FisheyeUniforms>.stride, index: 0)
        encoder.setFragmentTexture(atlas, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        let samples = self.samples
        drawable.addPresentedHandler { d in
            if d.presentedTime > 0 { samples.presented(d.presentedTime) }
        }
        buffer.addCompletedHandler { b in
            if b.gpuEndTime > b.gpuStartTime { samples.gpu(b.gpuEndTime - b.gpuStartTime) }
        }
        buffer.present(drawable)
        buffer.commit()
        samples.encode(now() - encodeStart)
    }
}

struct SpikeError: Error, CustomStringConvertible {
    var description: String
    init(_ d: String) { description = d }
}

extension NSColor {
    var simd: SIMD4<Float> {
        let c = usingColorSpace(.sRGB) ?? self
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), Float(c.alphaComponent))
    }
}
