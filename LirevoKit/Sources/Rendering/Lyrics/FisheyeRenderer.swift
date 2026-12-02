// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Metal
import QuartzCore
import os

/// MSL `FrameUniforms` ile birebir (bkz. `FisheyeShader`).
struct FisheyeFrameUniforms {
    var viewSize: SIMD2<Float>
    var lensRadius: SIMD2<Float>
    var lensPower: Float
    var scrimOpacity: Float
    var pad0: Float = 0
    var pad1: Float = 0
}

/// MSL `LineUniforms` ile birebir.
struct FisheyeLineUniforms {
    var center: SIMD2<Float>
    var size: SIMD2<Float>
    var textureSize: SIMD2<Float>
    var expand: Float
    var opacity: Float
    var state: Float
    var rowTop: Float
    var rowHeight: Float
    var activeRow: Float
    var wordStart: Float
    var fillX: Float
    var feather: Float
    var pad0: Float = 0
    var lyric: SIMD4<Float>
    var highlight: SIMD4<Float>
    var secondary: SIMD4<Float>
}

public enum FisheyeRendererError: Error {
    case noDevice
    case compile(String)
}

/// Fisheye stilini Metal ile çizer (M5-T10; docs/spikes/S6.md "Metal yolu").
///
/// - Satır dokuları (`LyricLineRaster`) bir kez üretilir ve görünür satırlar için önbellekte tutulur; karelerde yazı
///   işi yoktur. Uzak (küçük) satırlar mipmap'ten örneklenir.
/// - Kare başına: kayma konumu (`FisheyeScroll`), satır merkezleri (`FisheyeStack`), satır başına bir dörtgen.
/// - Eliptik lens (güç 0,35, ui_ux_brief §7.2): dikey yarıçap yüksekliğin %40'ı, yatay yarıçap satır genişliğinin
///   %60'ı. Lens merkezde ~1,54× büyüttüğü için dokular ekran ölçeğinin 1,5 katında üretilir (merkez satır keskin).
///
/// Ana iş parçacığında kullanılır.
@MainActor
public final class FisheyeRenderer {
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm
    /// ui_ux_brief §7.2: güç 0,35. Eliptik lens: dikey yarıçap görünüm yüksekliğinin %40'ı (S6), yatay yarıçap satır
    /// genişliğinin %60'ı (en çok görünümün yarısı).
    public static let lensPower: Float = 0.35
    public static let lensRadiusFraction: Float = 0.4
    public static let lensWidthFraction: Float = 0.6
    /// Lens merkezdeki büyütmeyi karşılayan doku örnekleme payı.
    static let supersample: CGFloat = 1.5

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let linePipeline: MTLRenderPipelineState
    private let scrimPipeline: MTLRenderPipelineState
    private var textures: [Int: (raster: LyricLineRaster, texture: MTLTexture)] = [:]
    private var cacheKey: CacheKey?
    private let timings = OSAllocatedUnfairLock(initialState: [Double]())

    /// Doku önbelleğinin geçerliliği (her karede karşılaştırılır; belgenin tamamı değil, kimliği).
    private struct CacheKey: Equatable {
        var trackID: String
        var lineCount: Int
        var fontSize: CGFloat
        var maxWidth: CGFloat
        var scale: CGFloat
    }

    /// Cihaz başına derlenmiş kütüphane.
    private static let libraries = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: MTLLibrary]())

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw FisheyeRendererError.noDevice }
        self.device = device
        self.queue = queue
        let library = try Self.library(for: device)
        func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Fisheye \(fragment)"
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = Self.pixelFormat
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        linePipeline = try pipeline("fisheyeLineVertex", "fisheyeLineFragment")
        scrimPipeline = try pipeline("fisheyeScrimVertex", "fisheyeScrimFragment")
    }

    static func library(for device: MTLDevice) throws -> MTLLibrary {
        let key = ObjectIdentifier(device)
        if let cached = libraries.withLock({ $0[key] }) { return cached }
        do {
            let library = try device.makeLibrary(source: FisheyeShader.source, options: nil)
            libraries.withLock { $0[key] = library }
            return library
        } catch {
            throw FisheyeRendererError.compile(String(describing: error))
        }
    }

    /// Bir kareyi `texture`'a kodlar. `viewSize` pt, `scale` piksel/pt.
    public func encode(into buffer: MTLCommandBuffer, texture: MTLTexture, timeline: LyricsTimeline, time: TimeInterval,
                       colors: LyricsColors, appearance: LyricsAppearance, viewSize: CGSize, scale: CGFloat) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        let lensOn = !appearance.reduceMotion
        let pixels = SIMD2(Float(viewSize.width * scale), Float(viewSize.height * scale))
        let lensRadius = lensOn
            ? SIMD2(min(pixels.x / 2, Float(appearance.maxWidth * scale) * Self.lensWidthFraction), pixels.y * Self.lensRadiusFraction)
            : SIMD2<Float>(0, 0)
        var frameUniforms = FisheyeFrameUniforms(viewSize: pixels, lensRadius: lensRadius, lensPower: Self.lensPower,
                                                 scrimOpacity: Float(appearance.scrimOpacity))
        if appearance.scrimOpacity > 0 {
            encoder.setRenderPipelineState(scrimPipeline)
            encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<FisheyeFrameUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<FisheyeFrameUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        let frame = timeline.frame(at: time)
        let lines = timeline.lines
        guard let position = FisheyeScroll.position(lines: lines, frame: frame, reduceMotion: appearance.reduceMotion) else { return }
        let rasterScale = scale * (lensOn ? Self.supersample : 1)
        prepareCache(CacheKey(trackID: timeline.document.trackID, lineCount: lines.count, fontSize: appearance.fontSize, maxWidth: appearance.maxWidth, scale: rasterScale))

        let range = FisheyeScroll.visibleRange(position: position, count: lines.count)
        let entries = range.map { line(at: $0, lines: lines, appearance: appearance, rasterScale: rasterScale) }
        // Görünümde (piksel) satır yükseklikleri: doku yüksekliği / örnekleme payı.
        let toView = Float(scale / rasterScale)
        let heights = entries.map { CGFloat(Float($0.raster.height) * toView) }
        let centers = FisheyeStack.centers(heights: heights, first: range.lowerBound, position: position,
                                           gap: appearance.fontSize * 0.3 * scale)
        // Lensin en büyük kayması: yarıçapın 1/√3'ünde radius × power × 0,385; payla 0,4.
        let expand = lensOn ? max(lensRadius.x, lensRadius.y) * Self.lensPower * 0.4 : 0
        let focus = frame.focusLineIndex()

        encoder.setRenderPipelineState(linePipeline)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<FisheyeFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<FisheyeFrameUniforms>.stride, index: 0)
        for (offset, index) in range.enumerated() {
            let entry = entries[offset]
            let distance = Double(index) - position
            let opacity = FisheyeScroll.opacity(distance)
            guard opacity > 0 else { continue }
            let lineScale = Float(FisheyeScroll.scale(distance))
            let raster = entry.raster
            var u = FisheyeLineUniforms(
                center: SIMD2(pixels.x / 2, pixels.y / 2 + Float(centers[offset])),
                size: SIMD2(Float(raster.width), Float(raster.height)) * toView * lineScale,
                textureSize: SIMD2(Float(raster.width), Float(raster.height)),
                expand: expand, opacity: Float(opacity), state: 0, rowTop: raster.rowTop, rowHeight: raster.rowHeight,
                activeRow: -1, wordStart: 0, fillX: 0, feather: 1,
                lyric: SIMD4(colors.lyric.float, 1), highlight: SIMD4(colors.highlight.float, 1),
                secondary: SIMD4(colors.secondary.float, 1))
            Self.applyState(&u, line: lines[index], index: index, raster: raster, frame: frame, isFocus: index == focus)
            encoder.setVertexBytes(&u, length: MemoryLayout<FisheyeLineUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<FisheyeLineUniforms>.stride, index: 1)
            encoder.setFragmentTexture(entry.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    /// Satırın renk durumu (FocusLine ile aynı kural): aktif satırda geçmiş kelimeler söz rengi, aktif kelime soldan
    /// sağa vurgu (`exact` keskin, `estimated` yumuşak kenar), gelecekler ikincil; diğer satırlar bitmişse geçmiş,
    /// değilse gelecek.
    nonisolated static func applyState(_ u: inout FisheyeLineUniforms, line: LyricLine, index: Int, raster: LyricLineRaster,
                           frame: LyricsFrame, isFocus: Bool) {
        let isActive = frame.lineIndex == index
        guard isActive, !raster.words.isEmpty, !line.words.isEmpty else {
            u.state = frame.time >= line.end ? 0 : 1
            return
        }
        u.state = 2
        guard let active = frame.wordIndex, raster.words.indices.contains(active) else {
            // Satır başladı, ilk kelime henüz değil: hepsi gelecek.
            u.activeRow = Float(raster.words[0].row)
            u.wordStart = raster.words[0].x0
            u.fillX = raster.words[0].x0
            return
        }
        let word = raster.words[active]
        let width = word.x1 - word.x0
        let soft = line.words[active].quality == .estimated
        u.activeRow = Float(word.row)
        u.wordStart = word.x0
        u.feather = soft ? max(width * 0.35, 1) : 1
        // Yumuşak kenar ilerleme 0'da tamamen solda, 1'de tamamen sağda (FillMask ile aynı).
        u.fillX = word.x0 - u.feather / 2 + Float(frame.wordProgress) * (width + u.feather)
    }

    private func prepareCache(_ key: CacheKey) {
        if key != cacheKey {
            textures.removeAll()
            cacheKey = key
        }
    }

    private func line(at index: Int, lines: [LyricLine], appearance: LyricsAppearance,
                      rasterScale: CGFloat) -> (raster: LyricLineRaster, texture: MTLTexture) {
        if let cached = textures[index] { return cached }
        let raster = LyricLineRaster.make(lines[index], fontSize: appearance.fontSize, maxWidth: appearance.maxWidth, scale: rasterScale)
        let texture = makeTexture(raster)
        // Görünür aralığın dışında kalanları bırak (en çok ~12 doku).
        if textures.count > 12 {
            for key in textures.keys.sorted(by: { abs($0 - index) > abs($1 - index) }).prefix(textures.count - 10) {
                textures[key] = nil
            }
        }
        textures[index] = (raster, texture)
        return (raster, texture)
    }

    private func makeTexture(_ raster: LyricLineRaster) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: raster.width,
                                                                  height: raster.height, mipmapped: true)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        raster.pixels.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, raster.width, raster.height), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: raster.width)
        }
        if texture.mipmapLevelCount > 1, let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            buffer.commit()
        }
        return texture
    }

    /// Katmana çizip sunar.
    public func render(layer: CAMetalLayer, timeline: LyricsTimeline, time: TimeInterval, colors: LyricsColors,
                       appearance: LyricsAppearance, viewSize: CGSize, scale: CGFloat) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        encode(into: buffer, texture: drawable.texture, timeline: timeline, time: time, colors: colors,
               appearance: appearance, viewSize: viewSize, scale: scale)
        buffer.present(drawable)
        let timings = timings
        buffer.addCompletedHandler { b in
            let gpu = b.gpuEndTime - b.gpuStartTime
            if gpu > 0 { timings.withLock { $0.append(gpu); if $0.count > 600 { $0.removeFirst($0.count - 600) } } }
        }
        buffer.commit()
    }

    /// Son ~600 karenin GPU süreleri (sn).
    public var recentGPUTimes: [Double] { timings.withLock { $0 } }

    /// Çevrimdışı çizim (testler, ölçüm): doku ve GPU süresi (sn); tamamlanmayı bekler.
    public func renderTexture(timeline: LyricsTimeline, time: TimeInterval, colors: LyricsColors, appearance: LyricsAppearance,
                              size: CGSize, scale: CGFloat = 1) -> (texture: MTLTexture, gpuSeconds: Double)? {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let buffer = queue.makeCommandBuffer() else { return nil }
        encode(into: buffer, texture: texture, timeline: timeline, time: time, colors: colors, appearance: appearance,
               viewSize: size, scale: scale)
        buffer.commit()
        buffer.waitUntilCompleted()
        return (texture, buffer.gpuEndTime - buffer.gpuStartTime)
    }

    /// Çevrimdışı çizim (testler): RGBA8 görüntü döndürür.
    public func renderImage(timeline: LyricsTimeline, time: TimeInterval, colors: LyricsColors, appearance: LyricsAppearance,
                            size: CGSize, scale: CGFloat = 1, background: SIMD3<Double>? = nil) -> CGImage? {
        guard let texture = renderTexture(timeline: timeline, time: time, colors: colors, appearance: appearance,
                                          size: size, scale: scale)?.texture else { return nil }
        let width = texture.width, height = texture.height
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&bgra, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // Önceden çarpılmış BGRA → zemin üstüne RGBA (zemin yoksa saydam).
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let bg = background.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) * 255 }
        for i in stride(from: 0, to: bgra.count, by: 4) {
            let a = Float(bgra[i + 3]) / 255
            let rgb = SIMD3(Float(bgra[i + 2]), Float(bgra[i + 1]), Float(bgra[i]))
            let out = bg.map { rgb + $0 * (1 - a) } ?? rgb
            rgba[i] = UInt8(min(out.x, 255)); rgba[i + 1] = UInt8(min(out.y, 255)); rgba[i + 2] = UInt8(min(out.z, 255))
            rgba[i + 3] = bg == nil ? bgra[i + 3] : 255
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: (bg == nil ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

extension SIMD3 where Scalar == Double {
    var float: SIMD3<Float> { SIMD3<Float>(Float(x), Float(y), Float(z)) }
}
