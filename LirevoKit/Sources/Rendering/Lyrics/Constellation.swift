// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Metal
import simd

/// Takımyıldız stili (M7S-T3, docs/ui_ux_brief.md §7.2): her satır bir takımyıldız. Söylenen her kelime bir düğüm
/// olarak belirir ve öncekine ince bir çizgiyle bağlanır; aktif kelimenin üstündeki nişangâh yeni düğüme kayar.
///
/// Okunurluk için yerleşim serbest dağılım değil, soldan sağa iki seviyeli bir dalga: kelimeler sırayla üst ve alt
/// seviyede dizilir; sağ kenara gelince metin gibi alt sıranın soluna geçer (sıralar arasında çizgi yok). Okuma
/// sırası çizgiyi izler.
enum ConstellationLayout {
    /// Odak (aktif) kelimenin yazı boyu, söz boyunun katı.
    static let heroScale: CGFloat = 1.5
    /// Geride kalan kelimenin ölçeği (aktife göre); bir-iki kelimelik satırda daha büyük kalır.
    static let pastScale = 0.5
    static let shortLinePastScale = 0.8
    /// Kutular arasında bırakılan pay (sıra yüksekliği oranı).
    static let margin = 0.15

    struct Result: Equatable {
        /// Kelime merkezleri (görünüm pikseli, takımyıldızın ortasına göre; `fit` öncesi).
        var positions: [SIMD2<Double>]
        /// Yeni sıranın ilk kelimesi: önceki kelimeye çizgi çekilmez (uzun çapraz çizgi sırayı keserdi).
        var rowStarts: Set<Int>
        /// Takımyıldız alana sığmıyorsa küçültme (konum ve boyut birlikte), en çok 1.
        var fit: Double
    }

    static func pastScale(wordCount: Int) -> Double { wordCount <= 2 ? shortLinePastScale : pastScale }

    static func hash(_ line: Int, _ word: Int, _ salt: UInt64) -> Double { CollageStack.hash(line, word, salt &+ 17) }

    /// Kelimelerin dikey yeri (sıra eksenine göre, sıra yüksekliği cinsinden): sırayla üst ve alt seviye; arada bir
    /// (%15, art arda değil) aynı seviyede kalır. Genlik kelimeden türetilir (0,45–0,6).
    static func levels(line: Int, count: Int) -> [Double] {
        var side = -1.0
        var stayed = false
        return (0..<count).map { i in
            if i > 0 {
                let stay = !stayed && hash(line, i, 1) < 0.15
                if !stay { side = -side }
                stayed = stay
            }
            return side * (0.45 + 0.15 * hash(line, i, 2))
        }
    }

    /// `widths`: kelimelerin aktif boydaki genişliği; `rowHeight`: aktif boydaki sıra yüksekliği (piksel).
    ///
    /// Kelimeler soldan sağa iki seviyeli bir dalgada dizilir. Ardışık iki kelime farklı seviyede olduğundan yatayda
    /// iç içe geçebilir; her kelime, aktif boyuyla bile, aynı seviyedeki önceki kelimelerin geride kalmış (küçük)
    /// kutularına değmeyecek kadar sağa konur. Sağ kenara gelince metin gibi alt sıranın soluna geçer.
    static func layout(line: Int, widths: [Double], rowHeight h: Double, maxWidth: Double, maxHeight: Double) -> Result {
        guard !widths.isEmpty else { return Result(positions: [], rowStarts: [], fit: 1) }
        let ps = pastScale(wordCount: widths.count)
        let m = margin * h
        // Sıra bandı: iki seviye (±0,6 h) + aktif kutu; sıralar arası pay.
        let rowSpacing = h * (1.2 + 1 + 0.25)
        var positions: [SIMD2<Double>] = []
        var rowStarts: Set<Int> = [0]
        var rowStart = 0
        var rowY = 0.0
        let levels = levels(line: line, count: widths.count)
        for i in widths.indices {
            var y = rowY + levels[i] * h
            var x = 0.0
            if i > rowStart {
                // Okuma sırası: öncekinin en az yarısının sağında başlar.
                x = positions[i - 1].x + widths[i - 1] * ps * 0.5 + m
                for j in rowStart..<i where abs(positions[j].y - y) < (h + h * ps) / 2 + m {
                    x = max(x, positions[j].x + (widths[j] * ps + widths[i]) / 2 + m)
                }
                if x + widths[i] / 2 - (positions[rowStart].x - widths[rowStart] / 2) > maxWidth {
                    rowY += rowSpacing
                    y = rowY + levels[i] * h
                    x = positions[rowStart].x - widths[rowStart] / 2 + widths[i] / 2
                    rowStart = i
                    rowStarts.insert(i)
                }
            } else {
                x = widths[i] / 2
            }
            positions.append(SIMD2(x, y))
        }
        // Ortala: kutular aktif boyda (her kelime bir an aktif), nişangâh için üstte pay.
        var low = SIMD2(Double.infinity, Double.infinity), high = -low
        for (p, w) in zip(positions, widths) {
            low = SIMD2(min(low.x, p.x - w / 2), min(low.y, p.y - h / 2 - h * 0.6))
            high = SIMD2(max(high.x, p.x + w / 2), max(high.y, p.y + h / 2))
        }
        let center = (low + high) / 2
        let size = high - low
        let fit = min(1, maxWidth / max(size.x, 1), maxHeight / max(size.y, 1))
        return Result(positions: positions.map { $0 - center }, rowStarts: rowStarts, fit: fit)
    }
}

/// Takımyıldızın bir andaki durumu (saf: aynı zaman aynı görüntü).
enum ConstellationState {
    struct Node: Equatable {
        var word: Int
        /// 1: aktif boy; geride kalınca `pastScale`'e iner.
        var scale: Double
        var opacity: Double
        var isActive: Bool
    }

    struct Edge: Equatable {
        var from: Int
        var to: Int
        /// 0…1: çizginin önceki düğümden uzama oranı.
        var grow: Double
        var opacity: Double
    }

    struct Reticle: Equatable {
        var from: Int
        var to: Int
        /// 0…1: öncekinden yeni düğüme kayma (yay, biraz aşabilir).
        var progress: Double
        var opacity: Double
    }

    struct Frame: Equatable {
        var line: Int
        var nodes: [Node]
        var edges: [Edge]
        var reticle: Reticle?
    }

    /// Kelimenin küçülmesi: sonraki kelime başlayınca hızlı yay.
    static let shrinkResponse = 0.3
    /// Nişangâhın kayması (response 0,35, damping 0,8).
    static let reticleResponse = 0.35
    static let reticleDamping = 0.8
    static let edgeGrow = 0.14
    static let pastOpacity = 0.6
    static let exitDuration = 0.35

    /// Kritik altı sönümlü yayın 0 → 1 basamak yanıtı.
    static func spring(_ elapsed: Double, response: Double, damping: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        guard elapsed < response * 4 else { return 1 }
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let omegaD = omega * (1 - damping * damping).squareRoot()
        return 1 - exp(-decay * elapsed) * (cos(omegaD * elapsed) + decay / omegaD * sin(omegaD * elapsed))
    }

    /// Kelimenin belirme süresi: `exact` 60 ms; `estimated` kelime süresinin ilk yarısında (en çok 300 ms);
    /// Hareketi Azalt 240 ms.
    static func appearDuration(_ word: LyricWord, reduceMotion: Bool) -> Double {
        if reduceMotion { return 0.24 }
        return word.quality == .estimated ? min(max((word.end - word.start) * 0.5, 0.06), 0.3) : 0.06
    }

    /// Bu anda çizilecek takımyıldızlar: odaktaki satır ve (yeni satırın ilk 350 ms'inde) sönen önceki satır.
    static func frames(lines: [LyricLine], time: TimeInterval, reduceMotion: Bool) -> [Frame] {
        guard let current = FocusStack.currentLine(lines, time: time) else { return [] }
        var result: [Frame] = []
        if current > 0 {
            let elapsed = time - FocusStack.start(of: lines[current])
            let limit = reduceMotion ? 0.24 : exitDuration
            if elapsed < limit, let exiting = frame(line: current - 1, lines: lines, time: time, reduceMotion: reduceMotion,
                                                    exitFade: 1 - elapsed / limit) {
                result.append(exiting)
            }
        }
        if let frame = frame(line: current, lines: lines, time: time, reduceMotion: reduceMotion, exitFade: nil) {
            result.append(frame)
        }
        return result
    }

    static func frame(line index: Int, lines: [LyricLine], time: TimeInterval, reduceMotion: Bool, exitFade: Double?) -> Frame? {
        let words = lines[index].words
        let started = exitFade == nil ? words.prefix { $0.start <= time }.count : words.count
        guard started > 0 else { return nil }
        let ps = ConstellationLayout.pastScale(wordCount: words.count)
        let fade = exitFade ?? 1
        var nodes: [Node] = []
        for i in 0..<started {
            let shrink: Double
            if i < started - 1 {
                shrink = reduceMotion ? 1 : spring(time - words[i + 1].start, response: shrinkResponse, damping: 0.9)
            } else {
                shrink = exitFade == nil ? 0 : 1
            }
            let ramp = min(max((time - words[i].start) / appearDuration(words[i], reduceMotion: reduceMotion), 0), 1)
            nodes.append(Node(word: i, scale: 1 + (ps - 1) * shrink,
                              opacity: (1 + (pastOpacity - 1) * shrink) * (exitFade == nil ? ramp : 1) * fade,
                              isActive: exitFade == nil && i == started - 1))
        }
        var edges: [Edge] = []
        for i in 1..<max(started, 1) {
            let elapsed = time - words[i].start
            let grow = reduceMotion || exitFade != nil ? 1 : FocusStack.easeOut(elapsed / edgeGrow)
            let age = Double(started - 1 - i)
            let ramp = reduceMotion && exitFade == nil ? min(max(elapsed / 0.24, 0), 1) : 1
            edges.append(Edge(from: i - 1, to: i, grow: grow, opacity: max(0.5 - 0.04 * age, 0.25) * ramp * fade))
        }
        var reticle: Reticle?
        if exitFade == nil {
            let active = started - 1
            let elapsed = time - words[active].start
            let progress = active == 0 || reduceMotion ? 1 : spring(elapsed, response: reticleResponse, damping: reticleDamping)
            let opacity = active == 0 || reduceMotion ? min(max(elapsed / 0.24, 0), 1) : 1
            reticle = Reticle(from: max(active - 1, 0), to: active, progress: progress, opacity: opacity)
        }
        return Frame(line: index, nodes: nodes, edges: edges, reticle: reticle)
    }
}

/// MSL `ShapeUniforms` ile birebir (Takımyıldız: çizgi ve nişangâh).
struct LyricsShapeUniforms {
    var a: SIMD2<Float>
    var b: SIMD2<Float>
    var thickness: Float
    var radius: Float = 0
    var opacity: Float
    var mode: Float = 0
    var color: SIMD4<Float>
    var accent: SIMD4<Float> = .zero
}

extension LyricsMetalRenderer {
    /// Takımyıldız (M7S-T3): satırın düğüm yerleşimi bir kez hesaplanır (`ConstellationLayout`), kare başına durum
    /// (`ConstellationState`) çizgileri, kelimeleri ve nişangâhı verir. Kelimeler Odak/Kolaj ile aynı boşluklu
    /// dokudan, aktif boyda rasterleştirilir; geride kalanlar mip düzeyinden küçülür.
    func encodeConstellation(_ encoder: MTLRenderCommandEncoder, frameUniforms: LyricsFrameUniforms, timeline: LyricsTimeline,
                             frame: LyricsFrame, colors: LyricsColors, appearance: LyricsAppearance, pixels: SIMD2<Float>,
                             scale: CGFloat, icons: LyricsIconSet?) {
        let lines = timeline.lines
        let frames = ConstellationState.frames(lines: lines, time: frame.time, reduceMotion: appearance.reduceMotion)
        guard !frames.isEmpty else { return }
        let heroScale = ConstellationLayout.heroScale
        let rasterScale = scale * Self.focusSupersample
        let key = CacheKey(trackID: timeline.document.trackID, lineCount: lines.count, fontSize: appearance.fontSize * heroScale,
                           maxWidth: appearance.maxWidth * heroScale, scale: rasterScale,
                           fontFamily: appearance.fontFamily, fontWeight: appearance.fontWeight)
        if constellationCache.key != key || constellationCache.size != pixels { constellationCache = (key, pixels, [:]) }
        let iconSet = icons?.trackID == timeline.document.trackID ? icons : nil
        let toView = Float(scale / rasterScale)
        let areaCenter = pixels / 2
        let maxWidth = Double(min(pixels.x, Float(appearance.maxWidth * scale))) * 0.92
        let maxHeight = Double(pixels.y) * 0.8
        let lyric = SIMD4(colors.lyric.float, 1), highlight = SIMD4(colors.highlight.float, 1)
        let secondary = SIMD4(colors.secondary.float, 1)
        let lineColor = (lyric + secondary) * 0.5
        let thickness = Float(1.25 * scale)

        var frameUniforms = frameUniforms
        frameUniforms.lensRadius = .zero
        frameUniforms.lensPower = 0
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)

        func drawShape(_ shape: LyricsShapeUniforms) {
            var shape = shape
            encoder.setVertexBytes(&shape, length: MemoryLayout<LyricsShapeUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&shape, length: MemoryLayout<LyricsShapeUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        var iconDraws: [(uniforms: LyricsIconUniforms, texture: MTLTexture)] = []
        for state in frames {
            let entry = isolatedWords(at: state.line, lines: lines, appearance: appearance, key: key)
            let raster = entry.raster, pad = entry.pad
            let words = raster.words
            guard !words.isEmpty else { continue }
            let rowHeight = (raster.rowHeight - pad * 2) * toView
            // Simgeli kelimenin düğümü yazı + sağındaki simge: yerleşim simgeye de yer ayırır.
            let lineIcons = iconSet?.icons(forLine: state.line) ?? []
            let heroIconSide = Float(LyricLineRaster.iconSide(fontSize: appearance.fontSize * heroScale, scale: scale))
            let extras = words.indices.map { i in lineIcons.contains { $0.wordIndex == i } ? heroIconSide * 1.25 : 0 }
            let layout: ConstellationLayout.Result
            if let cached = constellationCache.entries[state.line], cached.extras == extras {
                layout = cached.layout
            } else {
                layout = ConstellationLayout.layout(line: state.line,
                                                    widths: words.indices.map { Double((words[$0].x1 - words[$0].x0) * toView + extras[$0]) },
                                                    rowHeight: Double(rowHeight), maxWidth: maxWidth, maxHeight: maxHeight)
                constellationCache.entries[state.line] = (layout, extras)
            }
            let fit = Float(layout.fit)
            let scales = Dictionary(uniqueKeysWithValues: state.nodes.map { ($0.word, Float($0.scale)) })
            /// Düğümün (yazı + simge) merkezi.
            func center(_ i: Int) -> SIMD2<Float> {
                areaCenter + SIMD2(Float(layout.positions[i].x), Float(layout.positions[i].y)) * fit
            }
            /// Yazının merkezi: simge payı kadar solda.
            func textCenter(_ i: Int) -> SIMD2<Float> { center(i) - SIMD2(extras[i] * fit * (scales[i] ?? 1) / 2, 0) }
            func halfText(_ i: Int) -> SIMD2<Float> {
                SIMD2((words[i].x1 - words[i].x0) * toView, rowHeight) * fit * (scales[i] ?? 1) * 0.5
            }
            /// Düğüm kutusunun yarısı (yazı + simge): çizgiler bunun dışında başlar.
            func halfNode(_ i: Int) -> SIMD2<Float> { halfText(i) + SIMD2(extras[i] * fit * (scales[i] ?? 1) / 2, 0) }

            // Çizgiler: düğüm kutularının dışında başlar ve biter (yazının üstünden geçmez); uçlarında küçük nokta.
            encoder.setRenderPipelineState(shapePipeline)
            for edge in state.edges where layout.positions.indices.contains(edge.to) && !layout.rowStarts.contains(edge.to) {
                let a = center(edge.from), b = center(edge.to)
                let length = simd_length(b - a)
                guard length > 1 else { continue }
                let u = (b - a) / length
                func exit(_ half: SIMD2<Float>) -> Float {
                    let gap = rowHeight * fit * 0.12
                    return min((half.x + gap) / max(abs(u.x), 1e-3), (half.y + gap) / max(abs(u.y), 1e-3))
                }
                let ta = exit(halfNode(edge.from)), tb = exit(halfNode(edge.to))
                guard ta + tb < length else { continue }
                let start = a + u * ta
                let end = a + u * (ta + (length - ta - tb) * Float(edge.grow))
                let opacity = Float(edge.opacity)
                drawShape(LyricsShapeUniforms(a: start, b: end, thickness: thickness, opacity: opacity, color: lineColor))
                drawShape(LyricsShapeUniforms(a: start, b: start, thickness: thickness * 2.6, opacity: opacity * 1.4, color: lineColor))
                if edge.grow >= 1 {
                    drawShape(LyricsShapeUniforms(a: end, b: end, thickness: thickness * 2.6, opacity: opacity * 1.4, color: lineColor))
                }
            }

            // Kelimeler.
            encoder.setRenderPipelineState(wordPipeline)
            encoder.setFragmentTexture(entry.texture, index: 0)
            for node in state.nodes where words.indices.contains(node.word) && layout.positions.indices.contains(node.word) {
                let w = words[node.word]
                let y0 = Float(w.row) * raster.rowHeight
                let box = SIMD2(w.x1 - w.x0 + pad * 2, raster.rowHeight) * toView * fit * Float(node.scale)
                let past = Float(min(max((1 - node.scale) / (1 - ConstellationLayout.pastScale), 0), 1))
                var u = LyricsWordUniforms(
                    center: textCenter(node.word), size: box, uvRect: SIMD4(w.x0 - pad, y0, w.x1 + pad, y0 + raster.rowHeight),
                    textureSize: SIMD2(Float(raster.width), Float(raster.height)), opacity: Float(node.opacity),
                    color: lyric + (secondary - lyric) * past * 0.4, glowColor: highlight)
                if node.isActive, !appearance.reduceMotion { u.glow = 0.25 }
                encoder.setVertexBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

                guard let icon = iconSet?.icons(forLine: state.line).first(where: { $0.wordIndex == node.word }) else { continue }
                let side = Float(LyricLineRaster.iconSide(fontSize: appearance.fontSize * heroScale, scale: scale)) * fit * Float(node.scale)
                guard side >= 4, let image = iconTextures.texture(for: icon, side: max(Int(side.rounded()), 8)) else { continue }
                let elapsed = frame.time - lines[state.line].words[node.word].start
                let pop = appearance.reduceMotion || !node.isActive ? 1 : IconPop.popScale(elapsed) / IconPop.activeScale
                iconDraws.append((LyricsIconUniforms(
                    center: textCenter(node.word) + SIMD2(halfText(node.word).x + side * 0.25 + side / 2, 0), size: SIMD2(side, side),
                    expand: 0, opacity: Float(node.opacity), scale: Float(pop), isTemplate: image.isTemplate ? 1 : 0,
                    tint: node.isActive ? highlight : lyric), image.texture))
            }

            // Nişangâh: aktif kelimenin hemen üstünde; öncekinden yeni düğüme yayla kayar.
            if let reticle = state.reticle, layout.positions.indices.contains(reticle.to) {
                let radius = rowHeight * fit * 0.2
                func anchor(_ i: Int) -> SIMD2<Float> { textCenter(i) - SIMD2(0, halfText(i).y + radius * 1.5) }
                let p = anchor(reticle.from) + (anchor(reticle.to) - anchor(reticle.from)) * Float(reticle.progress)
                encoder.setRenderPipelineState(shapePipeline)
                drawShape(LyricsShapeUniforms(a: p, b: p, thickness: thickness, radius: radius, opacity: Float(reticle.opacity),
                                              mode: 1, color: SIMD4(colors.lyric.float, 0.85), accent: highlight))
            }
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
