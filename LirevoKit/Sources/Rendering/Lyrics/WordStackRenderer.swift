// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Metal
import simd

/// MSL `PaperUniforms` ile birebir (Kolaj: kâğıt şerit ve gölgesi).
struct LyricsPaperUniforms {
    var center: SIMD2<Float>
    var size: SIMD2<Float>
    var rotation: Float
    var skew: Float
    var opacity: Float
    var seed: Float
    var color: SIMD4<Float>
}

/// Kolaj stili (M7S-T2, docs/ui_ux_brief.md §7.2): Odak'ın yığını (`FocusStack`, `Config.collage`) üstünde kesilmiş
/// kâğıt görünümü. Odaktaki kelime eğik, kenarları hafif yamuk ve tırtıklı pastel bir şeritte; şerit itilince hızla
/// söner, kelime çıplak ve söz renginde yukarıda kalır. En çok 3 kelime.
///
/// - Her kelimenin açısı (±2–6°), eğikliği (kabaca beşte bir kelime italik görünüm) ve yana kayması kelimeden
///   türetilir: geri sarmada aynı görüntü.
/// - Yazı en az kalın (kesilmiş kâğıt hissi); yazı tipi ailesi kullanıcının.
/// - Hareketi Azalt: açı, eğiklik ve yapıştırma vuruşu yok; düz şerit, 240 ms belirme.
enum CollageStack {
    static let heroScale: CGFloat = 1.4
    static let anchor: CGFloat = 0.62
    /// Şerit, yazı kutusundan bu kadar taşar (sıra yüksekliği oranı): yatay, dikey.
    static let bandPadding = SIMD2<Float>(0.3, 0.04)
    /// Şerit, kelime itilirken derinlik bu değere gelince tamamen sönmüş olur.
    static let bandFadeDepth = 0.3

    /// Derinliğe göre ölçek: odak 1, bir önceki ~0,74, iki önceki ~0,62.
    static func scale(_ depth: Double) -> Double {
        0.55 + 0.45 * exp(-0.9 * max(depth, 0))
    }

    /// Odaktan yukarı uzaklık (odak sıra yüksekliği cinsinden): ölçek integrali, şerit payıyla.
    static func rise(_ depth: Double) -> Double {
        let d = max(depth, 0)
        return 1.3 * (0.55 * d + 0.45 / 0.9 * (1 - exp(-0.9 * d)))
    }

    static func hash(_ line: Int, _ word: Int, _ salt: UInt64) -> Double {
        var h = (UInt64(truncatingIfNeeded: line) &* 0x9E37_79B9_7F4A_7C15) ^ (UInt64(truncatingIfNeeded: word) &* 0xC2B2_AE3D_27D4_EB4F) ^ salt
        h ^= h >> 31
        h = h &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 29
        return Double(h % 10_000) / 9_999
    }

    /// Kelimenin açısı (radyan): ±2–6°, yönü kelimeden.
    static func rotation(line: Int, word: Int) -> Double {
        let degrees = 2 + 4 * hash(line, word, 1)
        return (hash(line, word, 2) < 0.5 ? -1 : 1) * degrees * Double.pi / 180
    }

    /// Yatay eğiklik: kabaca beşte bir kelime italik görünür.
    static func skew(line: Int, word: Int) -> Double {
        hash(line, word, 3) < 0.2 ? -0.14 : 0
    }

    /// Şerit rengi: vurgu renginin kâğıda (sıcak krem) doğru pastel hâli. Koyu vurgu renginde daha çok açılır: orta
    /// tonlu şeritte ne koyu ne açık yazı 4,5:1'e ulaşıyordu; göreli parlaklık en az 0,4.
    static func bandColor(_ highlight: SIMD3<Double>) -> SIMD3<Double> {
        let paper = SIMD3(0.97, 0.93, 0.86)
        var amount = 0.45
        var band = highlight + (paper - highlight) * amount
        while luminance(band) < 0.4, amount < 1 {
            amount = min(amount + 0.05, 1)
            band = highlight + (paper - highlight) * amount
        }
        return band
    }

    /// Şerit üstündeki yazı: koyu mürekkep ya da söz renginden kontrastı yüksek olan (WCAG göreli parlaklık).
    static func ink(on band: SIMD3<Double>, lyric: SIMD3<Double>) -> SIMD3<Double> {
        let dark = SIMD3(0.1, 0.09, 0.11)
        func contrast(_ c: SIMD3<Double>) -> Double {
            let a = luminance(band), b = luminance(c)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        return contrast(dark) >= contrast(lyric) ? dark : lyric
    }

    static func luminance(_ c: SIMD3<Double>) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.x) + 0.7152 * linear(c.y) + 0.0722 * linear(c.z)
    }

    /// Kâğıt hissi için yazı en az kalın.
    static func appearance(_ base: LyricsAppearance) -> LyricsAppearance {
        var look = base
        let order = LyricsFontWeight.allCases
        if let i = order.firstIndex(of: look.fontWeight), let bold = order.firstIndex(of: .bold), i < bold { look.fontWeight = .bold }
        return look
    }
}

extension LyricsStyle {
    /// Kelime stilleri (kelime başına dörtgen; Odak ve Kolaj `FocusStack` yığını, Takımyıldız düğümler).
    var isWordStyle: Bool { self == .focus || self == .collage || self == .constellation }
}

extension LyricsMetalRenderer {
    /// Kelime stillerinin dokusu: kelimeler ayrı sıralarda, boşluklu (`LyricLineRaster.makeIsolated`).
    func isolatedWords(at index: Int, lines: [LyricLine], appearance: LyricsAppearance,
                       key: CacheKey) -> (raster: LyricLineRaster, pad: Float, texture: MTLTexture) {
        if key != heroCache.key { heroCache = (key, [:]) }
        if let cached = heroCache.entries[index] { return cached }
        let made = LyricLineRaster.makeIsolated(lines[index], fontSize: key.fontSize, scale: key.scale, appearance: appearance)
        let entry = (made.raster, made.pad, makeTexture(made.raster))
        // Takımyıldız kümesi birkaç satıra yayılır: yakındaki satırlar kalır.
        if heroCache.entries.count > 10 {
            for old in heroCache.entries.keys where abs(old - index) > 6 { heroCache.entries[old] = nil }
        }
        heroCache.entries[index] = entry
        return entry
    }

    /// Odak (M7S-T1) ve Kolaj (M7S-T2): `FocusStack` yerleşimi, kelime başına bir dörtgen. Satırlar söz boyunun
    /// katında rasterleştirilir; geride kalan kelimeler aynı dokunun mip düzeylerinden küçülür (Odak'ta bulanıklaşır).
    /// Kolaj'da odak kelimesinin altında gölgeli kâğıt şerit. Simge, eşleşen kelimenin sağında kelimeyle küçülür.
    func encodeWordStack(_ encoder: MTLRenderCommandEncoder, style: LyricsStyle, frameUniforms: LyricsFrameUniforms,
                         timeline: LyricsTimeline, frame: LyricsFrame, colors: LyricsColors, appearance base: LyricsAppearance,
                         pixels: SIMD2<Float>, scale: CGFloat, icons: LyricsIconSet?) {
        let collage = style == .collage
        let appearance = collage ? CollageStack.appearance(base) : base
        let motion = !appearance.reduceMotion
        let lines = timeline.lines
        let items = FocusStack.items(lines: lines, time: frame.time, reduceMotion: appearance.reduceMotion,
                                     config: collage ? .collage : .focus)
        guard !items.isEmpty else { return }
        let heroScale = collage ? CollageStack.heroScale : FocusStack.heroScale
        let rasterScale = scale * Self.focusSupersample
        let key = CacheKey(trackID: timeline.document.trackID, lineCount: lines.count, fontSize: appearance.fontSize * heroScale,
                           maxWidth: appearance.maxWidth * heroScale, scale: rasterScale,
                           fontFamily: appearance.fontFamily, fontWeight: appearance.fontWeight)
        let iconSet = icons?.trackID == timeline.document.trackID ? icons : nil
        let toView = Float(scale / rasterScale)
        let anchor = SIMD2(pixels.x / 2, pixels.y * Float(collage ? CollageStack.anchor : FocusStack.anchor))
        // Yana kayma: yazı sütununun (en çok görünümün) %14'ü (Kolaj %10).
        let spread = min(pixels.x, Float(appearance.maxWidth * scale)) * (collage ? 0.1 : 0.14)
        let lyric = SIMD4(colors.lyric.float, 1), highlight = SIMD4(colors.highlight.float, 1)
        let secondary = SIMD4(colors.secondary.float, 1)
        let band = CollageStack.bandColor(colors.highlight)
        let bandColor = SIMD4(band.float, 1)
        let ink = SIMD4(CollageStack.ink(on: band, lyric: colors.lyric).float, 1)

        var frameUniforms = frameUniforms
        frameUniforms.lensRadius = .zero
        frameUniforms.lensPower = 0
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        var iconDraws: [(uniforms: LyricsIconUniforms, texture: MTLTexture)] = []
        for item in items {
            let entry = isolatedWords(at: item.line, lines: lines, appearance: appearance, key: key)
            let raster = entry.raster, pad = entry.pad
            guard raster.words.indices.contains(item.word) else { continue }
            let w = raster.words[item.word]
            let y0 = Float(w.row) * raster.rowHeight
            // Kutu boşluğuyla birlikte (bulanıklık ve parıltı kutunun içinde kalır).
            let box = SIMD2(w.x1 - w.x0 + pad * 2, raster.rowHeight) * toView
            let textWidth = (w.x1 - w.x0) * toView
            // Görünümden geniş kelime sığacak kadar küçülür (Kolaj'da şerit payıyla).
            let fit = min(1, pixels.x * (collage ? 0.8 : 0.92) / max(textWidth, 1))
            let rowHeight = (raster.rowHeight - pad * 2) * toView * fit
            let depthScale = Float(collage ? CollageStack.scale(item.depth) : FocusStack.scale(item.depth))
            let grow = depthScale * Float(item.punch)
            let size = box * fit * grow
            let textSize = SIMD2(textWidth * fit, rowHeight) * grow
            let rise = collage ? CollageStack.rise(item.depth) : FocusStack.rise(item.depth)
            let sideShift = collage ? 0.45 + 0.55 * min(item.depth, 1) : min(item.depth, 1)
            let center = anchor + SIMD2(Float(item.side * sideShift) * spread, -Float(rise) * rowHeight)
            let rotation = collage && motion ? Float(CollageStack.rotation(line: item.line, word: item.word)) : 0
            let skew = collage && motion ? Float(CollageStack.skew(line: item.line, word: item.word)) : 0

            // Renk: odak vurgu rengi (Kolaj'da şerit üstünde mürekkep), geride söz renginden ikincile.
            let focus = Float(max(0, 1 - item.depth * 2))
            let back = Float(min(max((item.depth - 1) / (collage ? 1 : 2), 0), 1))
            let past = lyric + (secondary - lyric) * back
            var color = item.depth < 0.5 ? lyric + (highlight - lyric) * focus : past

            if collage {
                // Şerit itilirken söner; yazı mürekkepten söz rengine döner.
                let bandAlpha = Float(max(0, 1 - item.depth / CollageStack.bandFadeDepth)) * Float(item.opacity)
                color = past + (ink - past) * Float(max(0, 1 - item.depth / CollageStack.bandFadeDepth))
                if bandAlpha > 0.002 {
                    let bandSize = textSize + SIMD2(CollageStack.bandPadding.x, CollageStack.bandPadding.y) * rowHeight * grow * 2
                    let seed = Float(CollageStack.hash(item.line, item.word, 4) * 100)
                    encoder.setRenderPipelineState(paperPipeline)
                    // Gölge: sağ alta kaymış, yarı saydam koyu kâğıt.
                    var shadow = LyricsPaperUniforms(center: center + SIMD2(0.05, 0.09) * rowHeight * grow, size: bandSize,
                                                     rotation: rotation, skew: skew, opacity: bandAlpha * 0.45, seed: seed,
                                                     color: SIMD4(0, 0, 0, 1))
                    encoder.setVertexBytes(&shadow, length: MemoryLayout<LyricsPaperUniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&shadow, length: MemoryLayout<LyricsPaperUniforms>.stride, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    var paper = shadow
                    paper.center = center
                    paper.opacity = bandAlpha
                    paper.color = bandColor
                    encoder.setVertexBytes(&paper, length: MemoryLayout<LyricsPaperUniforms>.stride, index: 1)
                    encoder.setFragmentBytes(&paper, length: MemoryLayout<LyricsPaperUniforms>.stride, index: 1)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            }

            var u = LyricsWordUniforms(
                center: center, size: size, uvRect: SIMD4(w.x0 - pad, y0, w.x1 + pad, y0 + raster.rowHeight),
                textureSize: SIMD2(Float(raster.width), Float(raster.height)), rotation: rotation, skew: skew,
                opacity: Float(item.opacity), lod: collage ? 0 : Float(FocusStack.blur(item.depth)), color: color,
                glowColor: highlight)
            if item.motion > 0 {
                // Geride kalanlar yukarı kayarken dikey, odak kelimesi vuruşta radyal bulanık.
                if item.depth > 0.05 {
                    u.blur = SIMD2(0, -Float(item.motion) * rowHeight * 0.22 * depthScale)
                } else {
                    u.zoomBlur = Float(item.motion) * 0.08
                }
            }
            if motion, !collage { u.glow = 0.3 * focus }
            encoder.setRenderPipelineState(wordPipeline)
            encoder.setVertexBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
            encoder.setFragmentTexture(entry.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            // Simge: kelimenin (Kolaj'da şeridin) sağında, kelimeyle aynı ölçek ve opaklıkta; yeni kelimede pop.
            guard let icon = iconSet?.icons(forLine: item.line).first(where: { $0.wordIndex == item.word }) else { continue }
            let side = Float(LyricLineRaster.iconSide(fontSize: appearance.fontSize * heroScale, scale: scale)) * fit * depthScale
            guard side >= 4, let image = iconTextures.texture(for: icon, side: max(Int(side.rounded()), 8)) else { continue }
            let elapsed = frame.time - lines[item.line].words[item.word].start
            let pop = !motion || item.depth > 0.5 ? 1 : IconPop.popScale(elapsed) / IconPop.activeScale
            let reach = textSize.x / 2 + (collage ? CollageStack.bandPadding.x * rowHeight * grow : 0)
            let offset = SIMD2(reach + side * 0.25 + side / 2, 0)
            let c = cos(rotation), s = sin(rotation)
            let tint = collage ? bandColor : (item.depth < 0.5 ? highlight : lyric)
            iconDraws.append((LyricsIconUniforms(
                center: center + SIMD2(offset.x * c - offset.y * s, offset.x * s + offset.y * c), size: SIMD2(side, side),
                expand: 0, opacity: Float(item.opacity), scale: Float(pop), isTemplate: image.isTemplate ? 1 : 0,
                tint: tint), image.texture))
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
}
