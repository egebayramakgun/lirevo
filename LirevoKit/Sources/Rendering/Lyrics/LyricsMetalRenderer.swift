// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Metal
import QuartzCore
import simd
import os

/// MSL `FrameUniforms` ile birebir (bkz. `LyricsMetalShader`).
struct LyricsFrameUniforms {
    var viewSize: SIMD2<Float>
    var lensRadius: SIMD2<Float> = .zero
    var lensPower: Float = 0
    var scrimOpacity: Float = 0
    var tilt: Float = 0
    var yaw: Float = 0
    var cameraDistance: Float = 1
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

/// MSL `LineUniforms` ile birebir.
struct LyricsLineUniforms {
    var center: SIMD2<Float>
    var size: SIMD2<Float>
    var textureSize: SIMD2<Float>
    var expand: Float
    var opacity: Float
    var state: Float
    var rowTop: Float
    var rowHeight: Float
    var activeRow: Float = -1
    var wordStart: Float = 0
    var fillX: Float = 0
    var feather: Float = 1
    var wordEnd: Float = 0
    var wordScale: Float = 1
    var glow: Float = 0
    var pastAlpha: Float = 0.9
    var futureAlpha: Float = 1
    var lyric: SIMD4<Float>
    var highlight: SIMD4<Float>
    var secondary: SIMD4<Float>
}

/// MSL `IconUniforms` ile birebir.
struct LyricsIconUniforms {
    var center: SIMD2<Float>
    var size: SIMD2<Float>
    var expand: Float
    var opacity: Float
    var scale: Float
    var isTemplate: Float
    var tint: SIMD4<Float>
}

/// MSL `WordUniforms` ile birebir (kelime dörtgeni; Odak stili).
struct LyricsWordUniforms {
    var center: SIMD2<Float>
    var size: SIMD2<Float>
    var uvRect: SIMD4<Float>
    var textureSize: SIMD2<Float>
    var rotation: Float = 0
    var skew: Float = 0
    var opacity: Float
    var lod: Float = 0
    var blur: SIMD2<Float> = .zero
    var zoomBlur: Float = 0
    var glow: Float = 0
    var margin: Float = 0
    var pad0: Float = 0
    var color: SIMD4<Float>
    var glowColor: SIMD4<Float> = .zero
}

public enum LyricsMetalError: Error {
    case noDevice
    case compile(String)
}

/// Ship stilinin duvar geometrisi (M5-T11, docs/ui_ux_brief.md §7.2): 18° eğim, Y ekseninde ±6° / 20 sn sallanma.
/// Shader'daki `shipProject` ile aynı hesap (testler ve yerleşim için Swift kopyası).
enum ShipWall {
    static let tilt = 18.0 * Double.pi / 180
    static let driftAmplitude = 6.0 * Double.pi / 180
    static let driftPeriod = 20.0
    /// Kameranın duvara uzaklığı, görünüm yüksekliği cinsinden (perspektifin gücü).
    static let cameraDistanceFactor = 1.6
    /// Aktif kelime (ui_ux_brief: ölçek 1,06, hafif glow).
    static let activeWordScale: Float = 1.06
    static let glow: Float = 0.3
    /// Geçmiş kelimeler söz rengi %90, gelecekler ikincil renk %45.
    static let pastAlpha: Float = 0.9
    static let futureAlpha: Float = 0.45
    /// Merkezin iki yanında görünen satır (duvar Fisheye'dan uzun).
    static let visibleRadius = 4.5

    /// Sallanma açısı (radyan): çalma zamanına bağlı sinüs (duraklatınca durur).
    static func yaw(at time: TimeInterval) -> Double {
        driftAmplitude * sin(2 * Double.pi * time / driftPeriod)
    }

    /// Duvar düzlemindeki nokta (görünüm merkezine göre, y aşağı) → görünümde konum (merkeze göre, y aşağı).
    static func project(_ p: SIMD2<Double>, viewHeight: Double, yaw: Double, tilt: Double = tilt) -> SIMD2<Double> {
        let y = -p.y
        let z = y * sin(tilt)
        let yt = y * cos(tilt)
        let x = p.x * cos(yaw) + z * sin(yaw)
        let zt = -p.x * sin(yaw) + z * cos(yaw)
        let d = viewHeight * cameraDistanceFactor
        let w = (d + zt) / d
        return SIMD2(x / w, -yt / w)
    }

    /// Derinliğe göre opaklık: merkezden uzaklaştıkça (duvarın üstü uzakta, altı yakında) solar.
    static func opacity(_ distance: Double) -> Double {
        max(0, 1 - abs(distance) / visibleRadius)
    }

    static func visibleRange(position: Double, count: Int) -> Range<Int> {
        let low = max(0, Int((position - visibleRadius).rounded(.up)))
        let high = min(count, Int((position + visibleRadius).rounded(.down)) + 1)
        return low < high ? low..<high : 0..<0
    }
}

/// Metal ile çizilen söz stilleri: Fisheye (M5-T10), Ship (M5-T11), simgeler (M5-T12), Odak (M7S-T1); docs/spikes/S6.md
/// "Metal yolu".
///
/// - Satır dokuları (`LyricLineRaster`) bir kez üretilir ve görünür satırlar için önbellekte tutulur; karelerde yazı
///   işi yoktur. Uzak (küçük) satırlar mipmap'ten örneklenir. Dokular ekran ölçeğinin 1,5 katında (Fisheye lensi
///   merkezde ~1,54×, Ship perspektifi yakın satırları büyütür).
/// - Kare başına: kayma konumu (`FisheyeScroll`), satır merkezleri (`FisheyeStack`), satır başına bir dörtgen.
/// - Fisheye: satırlar merkezden uzaklaştıkça küçülür; eliptik lens (güç 0,35): dikey yarıçap yüksekliğin %40'ı,
///   yatay yarıçap satır genişliğinin %60'ı.
/// - Ship: satırlar eşit boy, 18° eğik duvarda; Y ekseninde ±6° / 20 sn sallanma; aktif kelime 1,06 ve parıltılı.
/// - Hareketi Azalt: lens, eğim, sallanma, kayma ve kelime büyümesi kapalı.
///
/// Ana iş parçacığında kullanılır.
@MainActor
public final class LyricsMetalRenderer {
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm
    /// ui_ux_brief §7.2: güç 0,35. Eliptik lens: dikey yarıçap görünüm yüksekliğinin %40'ı (S6), yatay yarıçap satır
    /// genişliğinin %60'ı (en çok görünümün yarısı).
    public static let lensPower: Float = 0.35
    public static let lensRadiusFraction: Float = 0.4
    public static let lensWidthFraction: Float = 0.6
    /// Doku örnekleme payı (lens ve perspektif büyütmesi).
    static let supersample: CGFloat = 1.5
    /// Odak: doku zaten büyük yazıyla; pay yalnız vuruş büyümesi (1,18) için.
    static let focusSupersample: CGFloat = 1.25

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let fisheyePipeline: MTLRenderPipelineState
    private let shipPipeline: MTLRenderPipelineState
    private let scrimPipeline: MTLRenderPipelineState
    private let iconPipeline: MTLRenderPipelineState
    private let shipIconPipeline: MTLRenderPipelineState
    private let wordPipeline: MTLRenderPipelineState
    private let iconTextures: IconTextures
    /// Satır stilleri (Fisheye, Ship) ve kelime stilleri (Odak: büyük yazı) ayrı önbellekte.
    private var lineCache = LineTextureCache()
    private var heroCache: (key: CacheKey?, entries: [Int: (raster: LyricLineRaster, pad: Float, texture: MTLTexture)]) = (nil, [:])
    private let timings = OSAllocatedUnfairLock(initialState: [Double]())

    /// Satır dokuları: geçerlilik anahtarı + satır indeksine göre dokular.
    private struct LineTextureCache {
        var key: CacheKey?
        var entries: [Int: (raster: LyricLineRaster, texture: MTLTexture)] = [:]
    }

    /// Doku önbelleğinin geçerliliği (her karede karşılaştırılır; belgenin tamamı değil, kimliği).
    private struct CacheKey: Equatable {
        var trackID: String
        var lineCount: Int
        var fontSize: CGFloat
        var maxWidth: CGFloat
        var scale: CGFloat
        var fontFamily: LyricsFontFamily
        var fontWeight: LyricsFontWeight
    }

    /// Cihaz başına derlenmiş kütüphane.
    private static let libraries = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: MTLLibrary]())

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw LyricsMetalError.noDevice }
        self.device = device
        self.queue = queue
        let library = try Self.library(for: device)
        func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Lyrics \(fragment)"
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
        fisheyePipeline = try pipeline("fisheyeLineVertex", "fisheyeLineFragment")
        shipPipeline = try pipeline("shipLineVertex", "shipLineFragment")
        scrimPipeline = try pipeline("lyricsScrimVertex", "lyricsScrimFragment")
        iconPipeline = try pipeline("fisheyeIconVertex", "fisheyeIconFragment")
        shipIconPipeline = try pipeline("shipIconVertex", "shipIconFragment")
        wordPipeline = try pipeline("wordVertex", "wordFragment")
        iconTextures = IconTextures(device: device, queue: queue)
    }

    static func library(for device: MTLDevice) throws -> MTLLibrary {
        let key = ObjectIdentifier(device)
        if let cached = libraries.withLock({ $0[key] }) { return cached }
        do {
            let library = try device.makeLibrary(source: LyricsMetalShader.source, options: nil)
            libraries.withLock { $0[key] = library }
            return library
        } catch {
            throw LyricsMetalError.compile(String(describing: error))
        }
    }

    /// Bir kareyi `texture`'a kodlar. `viewSize` pt, `scale` piksel/pt. `style` Fisheye, Fisheye Visual ya da Ship
    /// (SwiftUI stilleri bu yoldan geçmez). `icons` yalnız Fisheye Visual'da ve aynı parçaya aitse çizilir.
    public func encode(into buffer: MTLCommandBuffer, texture: MTLTexture, style: LyricsStyle, timeline: LyricsTimeline,
                       time: TimeInterval, colors: LyricsColors, appearance: LyricsAppearance, viewSize: CGSize, scale: CGFloat,
                       icons: LyricsIconSet? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        let ship = style == .ship
        let motion = !appearance.reduceMotion
        let pixels = SIMD2(Float(viewSize.width * scale), Float(viewSize.height * scale))
        var frameUniforms = LyricsFrameUniforms(viewSize: pixels, scrimOpacity: Float(appearance.scrimOpacity))
        if ship {
            frameUniforms.tilt = motion ? Float(ShipWall.tilt) : 0
            frameUniforms.yaw = motion ? Float(ShipWall.yaw(at: time)) : 0
            frameUniforms.cameraDistance = pixels.y * Float(ShipWall.cameraDistanceFactor)
        } else if motion {
            frameUniforms.lensRadius = SIMD2(min(pixels.x / 2, Float(appearance.maxWidth * scale) * Self.lensWidthFraction),
                                             pixels.y * Self.lensRadiusFraction)
            frameUniforms.lensPower = Self.lensPower
        }
        if appearance.scrimOpacity > 0 {
            encoder.setRenderPipelineState(scrimPipeline)
            encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        let frame = timeline.frame(at: time)
        let lines = timeline.lines
        // Odak: kelime zamanı olan satırlarda kelime yığını; kelimesiz satırda (senkronsuz söz) sade kayan satırlar.
        if style == .focus, FocusStack.currentLine(lines, time: time).map({ !lines[$0].words.isEmpty }) ?? true {
            encodeFocus(encoder, frameUniforms: frameUniforms, timeline: timeline, frame: frame, colors: colors,
                        appearance: appearance, pixels: pixels, scale: scale, icons: icons)
            return
        }
        guard let position = FisheyeScroll.position(lines: lines, frame: frame, reduceMotion: appearance.reduceMotion) else { return }
        let rasterScale = scale * Self.supersample
        let key = CacheKey(trackID: timeline.document.trackID, lineCount: lines.count, fontSize: appearance.fontSize,
                           maxWidth: appearance.maxWidth, scale: rasterScale, fontFamily: appearance.fontFamily,
                           fontWeight: appearance.fontWeight)

        let range = ship ? ShipWall.visibleRange(position: position, count: lines.count)
            : FisheyeScroll.visibleRange(position: position, count: lines.count)
        // Kelime simgeleri Fisheye ve Ship'te (Kelime simgeleri ayarı açıkken model doldurur; M7'de Fisheye Visual kaldırıldı).
        let iconSet = icons?.trackID == timeline.document.trackID ? icons : nil
        let entries = range.map {
            line(at: $0, lines: lines, appearance: appearance, key: key, iconSlots: iconSet?.icons(forLine: $0).count ?? 0,
                 cache: &lineCache)
        }
        // Görünümde (piksel) satır yükseklikleri: doku yüksekliği / örnekleme payı.
        let toView = Float(scale / rasterScale)
        let heights = entries.map { CGFloat(Float($0.raster.height) * toView) }
        let lineScale: (Double) -> Double = ship ? { _ in 1.0 } : { FisheyeScroll.scale($0) }
        let centers = FisheyeStack.centers(heights: heights, first: range.lowerBound, position: position,
                                           gap: appearance.fontSize * (ship ? 0.15 : 0.3) * scale, scale: lineScale)
        // Fisheye: lensin en büyük kayması (yarıçapın 1/√3'ünde radius × power × 0,385; payla 0,4). Ship: aktif
        // kelimenin büyümesi için pay.
        let expand: Float = ship ? Float(appearance.fontSize * scale) * 0.1
            : max(frameUniforms.lensRadius.x, frameUniforms.lensRadius.y) * Self.lensPower * 0.4

        var iconDraws: [(uniforms: LyricsIconUniforms, texture: MTLTexture)] = []
        encoder.setRenderPipelineState(ship ? shipPipeline : fisheyePipeline)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        for (offset, index) in range.enumerated() {
            let entry = entries[offset]
            let distance = Double(index) - position
            let opacity = ship ? ShipWall.opacity(distance) : FisheyeScroll.opacity(distance)
            guard opacity > 0 else { continue }
            let raster = entry.raster
            var u = LyricsLineUniforms(
                center: SIMD2(pixels.x / 2, pixels.y / 2 + Float(centers[offset])),
                size: SIMD2(Float(raster.width), Float(raster.height)) * toView * Float(lineScale(distance)),
                textureSize: SIMD2(Float(raster.width), Float(raster.height)),
                expand: expand, opacity: Float(opacity), state: 0, rowTop: raster.rowTop, rowHeight: raster.rowHeight,
                lyric: SIMD4(colors.lyric.float, 1), highlight: SIMD4(colors.highlight.float, 1),
                secondary: SIMD4(colors.secondary.float, 1))
            if ship {
                u.pastAlpha = ShipWall.pastAlpha
                u.futureAlpha = ShipWall.futureAlpha
            }
            Self.applyState(&u, line: lines[index], index: index, raster: raster, frame: frame)
            if ship, u.state == 2, motion {
                u.wordScale = ShipWall.activeWordScale
                u.glow = ShipWall.glow
            }
            encoder.setVertexBytes(&u, length: MemoryLayout<LyricsLineUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<LyricsLineUniforms>.stride, index: 1)
            encoder.setFragmentTexture(entry.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            // Satır sonundaki simgeler (dokudaki yuvaların görünümdeki yeri, satırla aynı ölçekte).
            if let iconSet {
                let lineIcons = iconSet.icons(forLine: index)
                let side = Int(LyricLineRaster.iconSide(fontSize: appearance.fontSize, scale: scale).rounded())
                for (slot, icon) in zip(raster.icons, lineIcons) {
                    let state = IconPop.state(icon, line: lines[index], lineIndex: index, frame: frame,
                                              inFocus: index == frame.focusLineIndex(), reduceMotion: appearance.reduceMotion)
                    guard state.opacity > 0, state.scale > 0.01,
                          let image = iconTextures.texture(for: icon, side: max(side, 8)) else { continue }
                    let slotCenter = SIMD2((slot.x0 + slot.x1) / 2, raster.rowTop + (Float(slot.row) + 0.5) * raster.rowHeight)
                    let offset = (slotCenter - u.textureSize / 2) * toView * Float(lineScale(distance))
                    let iconSide = (slot.x1 - slot.x0) * toView * Float(lineScale(distance))
                    let active = frame.lineIndex == index
                    let tint = active ? SIMD4(colors.highlight.float, 1) : SIMD4(colors.lyric.float, 1)
                    iconDraws.append((LyricsIconUniforms(
                        center: u.center + offset, size: SIMD2(iconSide, iconSide), expand: expand,
                        opacity: Float(state.opacity * opacity), scale: Float(state.scale), isTemplate: image.isTemplate ? 1 : 0,
                        tint: tint), image.texture))
                }
            }
        }
        guard !iconDraws.isEmpty else { return }
        encoder.setRenderPipelineState(ship ? shipIconPipeline : iconPipeline)
        for var draw in iconDraws {
            encoder.setVertexBytes(&draw.uniforms, length: MemoryLayout<LyricsIconUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&draw.uniforms, length: MemoryLayout<LyricsIconUniforms>.stride, index: 1)
            encoder.setFragmentTexture(draw.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    /// Satırın renk durumu (FocusLine ile aynı kural): aktif satırda geçmiş kelimeler söz rengi, aktif kelime soldan
    /// sağa vurgu (`exact` keskin, `estimated` yumuşak kenar), gelecekler ikincil; diğer satırlar bitmişse geçmiş,
    /// değilse gelecek.
    nonisolated static func applyState(_ u: inout LyricsLineUniforms, line: LyricLine, index: Int, raster: LyricLineRaster,
                                       frame: LyricsFrame) {
        let isActive = frame.lineIndex == index
        guard isActive, !raster.words.isEmpty, !line.words.isEmpty else {
            // Kelime zamanı olmayan aktif satır (senkronsuz yavaş kayan mod) bütün olarak söz renginde.
            u.state = isActive || frame.time >= line.end ? 0 : 1
            return
        }
        u.state = 2
        guard let active = frame.wordIndex, raster.words.indices.contains(active) else {
            // Satır başladı, ilk kelime henüz değil: hepsi gelecek.
            u.activeRow = Float(raster.words[0].row)
            u.wordStart = raster.words[0].x0
            u.wordEnd = raster.words[0].x0
            u.fillX = raster.words[0].x0
            return
        }
        let word = raster.words[active]
        let width = word.x1 - word.x0
        let soft = line.words[active].quality == .estimated
        u.activeRow = Float(word.row)
        u.wordStart = word.x0
        u.wordEnd = word.x1
        u.feather = soft ? max(width * 0.35, 1) : 1
        // Yumuşak kenar ilerleme 0'da tamamen solda, 1'de tamamen sağda (FillMask ile aynı).
        u.fillX = word.x0 - u.feather / 2 + Float(frame.wordProgress) * (width + u.feather)
    }

    /// Odak dokusu: kelimeler ayrı sıralarda, boşluklu (`LyricLineRaster.makeIsolated`).
    private func isolatedWords(at index: Int, lines: [LyricLine], appearance: LyricsAppearance,
                               key: CacheKey) -> (raster: LyricLineRaster, pad: Float, texture: MTLTexture) {
        if key != heroCache.key { heroCache = (key, [:]) }
        if let cached = heroCache.entries[index] { return cached }
        let made = LyricLineRaster.makeIsolated(lines[index], fontSize: key.fontSize, scale: key.scale, appearance: appearance)
        let entry = (made.raster, made.pad, makeTexture(made.raster))
        if heroCache.entries.count > 6 {
            for old in heroCache.entries.keys where abs(old - index) > 2 { heroCache.entries[old] = nil }
        }
        heroCache.entries[index] = entry
        return entry
    }

    /// `key` değişince önbellek boşalır. Satır `key.fontSize` ve `key.maxWidth` ile, `key.scale` piksel/pt'de çizilir.
    private func line(at index: Int, lines: [LyricLine], appearance: LyricsAppearance, key: CacheKey, iconSlots: Int,
                      cache: inout LineTextureCache) -> (raster: LyricLineRaster, texture: MTLTexture) {
        if key != cache.key {
            cache.entries.removeAll()
            cache.key = key
        }
        // Simgeler sözlerden sonra gelir (eşleyici asenkron): yuva sayısı değişince satır yeniden rasterleştirilir.
        if let cached = cache.entries[index], cached.raster.icons.count == iconSlots { return cached }
        let raster = LyricLineRaster.make(lines[index], fontSize: key.fontSize, maxWidth: key.maxWidth,
                                          scale: key.scale, iconSlots: iconSlots, appearance: appearance)
        let texture = makeTexture(raster)
        // Görünür aralığın dışında kalanları bırak (en çok ~14 doku).
        if cache.entries.count > 14 {
            for old in cache.entries.keys.sorted(by: { abs($0 - index) > abs($1 - index) }).prefix(cache.entries.count - 12) {
                cache.entries[old] = nil
            }
        }
        cache.entries[index] = (raster, texture)
        return (raster, texture)
    }

    // MARK: Odak

    /// Odak stili (M7S-T1): `FocusStack` yerleşimi, kelime başına bir dörtgen. Satırlar söz boyunun
    /// `FocusStack.heroScale` katında rasterleştirilir; geride kalan kelimeler aynı dokunun mip düzeylerinden
    /// küçülüp bulanıklaşır. Simge, eşleşen kelimenin sağında kelimeyle birlikte küçülür.
    private func encodeFocus(_ encoder: MTLRenderCommandEncoder, frameUniforms: LyricsFrameUniforms, timeline: LyricsTimeline,
                             frame: LyricsFrame, colors: LyricsColors, appearance: LyricsAppearance, pixels: SIMD2<Float>,
                             scale: CGFloat, icons: LyricsIconSet?) {
        let lines = timeline.lines
        let items = FocusStack.items(lines: lines, time: frame.time, reduceMotion: appearance.reduceMotion)
        guard !items.isEmpty else { return }
        let rasterScale = scale * Self.focusSupersample
        let key = CacheKey(trackID: timeline.document.trackID, lineCount: lines.count,
                           fontSize: appearance.fontSize * FocusStack.heroScale,
                           maxWidth: appearance.maxWidth * FocusStack.heroScale, scale: rasterScale,
                           fontFamily: appearance.fontFamily, fontWeight: appearance.fontWeight)
        let iconSet = icons?.trackID == timeline.document.trackID ? icons : nil
        let toView = Float(scale / rasterScale)
        let anchor = SIMD2(pixels.x / 2, pixels.y * Float(FocusStack.anchor))
        // Yana kayma: yazı sütununun (en çok görünümün) %14'ü.
        let spread = min(pixels.x, Float(appearance.maxWidth * scale)) * 0.14
        let lyric = SIMD4(colors.lyric.float, 1), highlight = SIMD4(colors.highlight.float, 1)
        let secondary = SIMD4(colors.secondary.float, 1)

        var frameUniforms = frameUniforms
        frameUniforms.lensRadius = .zero
        frameUniforms.lensPower = 0
        var iconDraws: [(uniforms: LyricsIconUniforms, texture: MTLTexture)] = []
        encoder.setRenderPipelineState(wordPipeline)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        for item in items {
            let entry = isolatedWords(at: item.line, lines: lines, appearance: appearance, key: key)
            let raster = entry.raster, pad = entry.pad
            guard raster.words.indices.contains(item.word) else { continue }
            let w = raster.words[item.word]
            let y0 = Float(w.row) * raster.rowHeight
            // Kutu boşluğuyla birlikte (bulanıklık ve parıltı kutunun içinde kalır).
            let box = SIMD2(w.x1 - w.x0 + pad * 2, raster.rowHeight) * toView
            let textWidth = (w.x1 - w.x0) * toView
            // Görünümden geniş kelime sığacak kadar küçülür.
            let fit = min(1, pixels.x * 0.92 / max(textWidth, 1))
            let rowHeight = (raster.rowHeight - pad * 2) * toView * fit
            let depthScale = Float(FocusStack.scale(item.depth))
            let size = box * fit * depthScale * Float(item.punch)
            let textSize = SIMD2(textWidth, rowHeight) * depthScale * Float(item.punch)
            let center = anchor + SIMD2(Float(item.side) * spread * Float(min(item.depth, 1)),
                                        -Float(FocusStack.rise(item.depth)) * rowHeight)
            // Renk: odak vurgu rengi, geride söz renginden ikincile.
            let focus = Float(max(0, 1 - item.depth * 2))
            let back = Float(min(max((item.depth - 1) / 2, 0), 1))
            let color = item.depth < 0.5 ? lyric + (highlight - lyric) * focus : lyric + (secondary - lyric) * back
            var u = LyricsWordUniforms(
                center: center, size: size, uvRect: SIMD4(w.x0 - pad, y0, w.x1 + pad, y0 + raster.rowHeight),
                textureSize: SIMD2(Float(raster.width), Float(raster.height)), opacity: Float(item.opacity),
                lod: Float(FocusStack.blur(item.depth)), color: color, glowColor: highlight)
            if item.motion > 0 {
                // Geride kalanlar yukarı kayarken dikey, odak kelimesi vuruşta radyal bulanık.
                if item.depth > 0.05 {
                    u.blur = SIMD2(0, -Float(item.motion) * rowHeight * 0.22 * depthScale)
                } else {
                    u.zoomBlur = Float(item.motion) * 0.08
                }
            }
            if !appearance.reduceMotion { u.glow = 0.3 * focus }
            encoder.setVertexBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
            encoder.setFragmentTexture(entry.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            // Simge: kelimenin sağında, kelimeyle aynı ölçek ve opaklıkta; yeni kelimede pop.
            guard let icon = iconSet?.icons(forLine: item.line).first(where: { $0.wordIndex == item.word }) else { continue }
            let side = Float(LyricLineRaster.iconSide(fontSize: appearance.fontSize * FocusStack.heroScale, scale: scale)) * fit * depthScale
            guard side >= 4, let image = iconTextures.texture(for: icon, side: max(Int(side.rounded()), 8)) else { continue }
            let elapsed = frame.time - lines[item.line].words[item.word].start
            let pop = appearance.reduceMotion || item.depth > 0.5 ? 1 : IconPop.popScale(elapsed) / IconPop.activeScale
            iconDraws.append((LyricsIconUniforms(
                center: center + SIMD2(textSize.x / 2 + side * 0.25 + side / 2, 0), size: SIMD2(side, side), expand: 0,
                opacity: Float(item.opacity), scale: Float(pop), isTemplate: image.isTemplate ? 1 : 0,
                tint: item.depth < 0.5 ? highlight : lyric), image.texture))
        }
        guard !iconDraws.isEmpty else { return }
        encoder.setRenderPipelineState(iconPipeline)
        for var draw in iconDraws {
            encoder.setVertexBytes(&draw.uniforms, length: MemoryLayout<LyricsIconUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&draw.uniforms, length: MemoryLayout<LyricsIconUniforms>.stride, index: 1)
            encoder.setFragmentTexture(draw.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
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
    public func render(layer: CAMetalLayer, style: LyricsStyle, timeline: LyricsTimeline, time: TimeInterval,
                       colors: LyricsColors, appearance: LyricsAppearance, viewSize: CGSize, scale: CGFloat,
                       icons: LyricsIconSet? = nil) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        encode(into: buffer, texture: drawable.texture, style: style, timeline: timeline, time: time, colors: colors,
               appearance: appearance, viewSize: viewSize, scale: scale, icons: icons)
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
    public func renderTexture(style: LyricsStyle = .fisheye, timeline: LyricsTimeline, time: TimeInterval, colors: LyricsColors,
                              appearance: LyricsAppearance, size: CGSize, scale: CGFloat = 1,
                              icons: LyricsIconSet? = nil) -> (texture: MTLTexture, gpuSeconds: Double)? {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let buffer = queue.makeCommandBuffer() else { return nil }
        encode(into: buffer, texture: texture, style: style, timeline: timeline, time: time, colors: colors,
               appearance: appearance, viewSize: size, scale: scale, icons: icons)
        buffer.commit()
        buffer.waitUntilCompleted()
        return (texture, buffer.gpuEndTime - buffer.gpuStartTime)
    }

    /// Çevrimdışı çizim (testler): RGBA8 görüntü döndürür.
    public func renderImage(style: LyricsStyle = .fisheye, timeline: LyricsTimeline, time: TimeInterval, colors: LyricsColors,
                            appearance: LyricsAppearance, size: CGSize, scale: CGFloat = 1,
                            background: SIMD3<Double>? = nil, icons: LyricsIconSet? = nil) -> CGImage? {
        guard let texture = renderTexture(style: style, timeline: timeline, time: time, colors: colors, appearance: appearance,
                                          size: size, scale: scale, icons: icons)?.texture else { return nil }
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
