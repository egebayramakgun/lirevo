// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Metal
import simd

/// Takımyıldız stili (M7S-T3, docs/ui_ux_brief.md §7.2): sözler bir yıldız haritası. Her kelime alana serbestçe
/// dağılmış bir yıldız (parlak nokta) ve altında küçük etiketi; ardışık kelimeler ince düz çizgilerle bağlanır, çizgiler
/// birbirini keser. Ağ birkaç satır boyunca büyür (en çok `maxNodes` düğüm ya da uzun arada yeni küme). Aktif kelime
/// büyük; yıldızındaki nişangâh öncekinden yeni yıldıza kayar.
///
/// Kullanıcı kararı (2026-12-19): ilk sürümün okunurluk için soldan sağa dalgası istenen görünüm değildi; serbest
/// yıldız haritası istendi. Okuma sırasını çizgi ve nişangâh taşır.
enum ConstellationLayout {
    /// Aktif kelimenin yazı boyu, söz boyunun katı.
    static let heroScale: CGFloat = 1.5
    /// Etiket ölçeği (aktife göre): sıradan kelime ve satır sonu (çapa) kelimesi.
    static let labelScale = 0.34
    static let anchorScale = 0.46
    /// Bir kümede en çok düğüm; satır bölünmez (tek başına daha uzun satır kendi kümesi). Küçük alanda daha az
    /// (`capacity`).
    static let maxNodes = 18
    /// Satırlar arasında bu kadar boşluk varsa yeni küme (uzun ara).
    static let clusterGap = 5.0
    /// Etiketin yıldızın altında başladığı pay (etiket yüksekliği oranı).
    static let labelGap = 0.35

    /// Satır başına küme numarası: satırlar sırayla eklenir; düğüm sınırı aşılınca ya da uzun aradan sonra yeni küme.
    /// Alana sığan düğüm sayısı: alan / (etiket yüksekliği² × 28), 6…18. Masaüstü katmanı ve Sahne Modu çoğunlukla
    /// 18; küçük pencerede daha az.
    static func capacity(area: SIMD2<Double>, labelHeight: Double) -> Int {
        min(max(Int(area.x * area.y / max(labelHeight * labelHeight * 28, 1)), 6), maxNodes)
    }

    static func clusters(_ lines: [LyricLine], maxNodes: Int = maxNodes) -> [Int] {
        var result: [Int] = []
        var cluster = 0, count = 0
        for (i, line) in lines.enumerated() {
            let words = line.words.count
            let gap = i > 0 ? FocusStack.start(of: line) - lines[i - 1].end : 0
            if i > 0, count > 0, count + words > maxNodes || gap >= clusterGap {
                cluster += 1
                count = 0
            }
            count += words
            result.append(cluster)
        }
        return result
    }

    static func hash(_ seed: Int, _ index: Int, _ salt: UInt64) -> Double { CollageStack.hash(seed, index, salt &+ 31) }

    /// Kümedeki düğümlerin yeri (alan merkezine göre piksel).
    ///
    /// - `labels`: etiket boyutları; `heroes`: aynı kelimenin aktif boydaki boyutu (piksel). Yazı yıldızın altında
    ///   ortalanır (`labelGap`).
    /// - Her düğüm bir öncekinden rastgele yönde, alanın boyutuyla orantılı uzaklıkta denenir (24 aday, kümeden
    ///   türetilmiş tohumla). Aktif boydaki yazısı önceki etiketlere değmeyen adaylardan önceki yıldızlara en uzak olanı
    ///   seçilir (bir eşiğe kadar; ağ alanın boş kısımlarına yayılır ama kenarlara dizilmez); hiçbiri değmeden sığmıyorsa
    ///   en açık olanı. Böylece çizgiler uzun
    ///   ve kesişen, etiketler birbirine binmeyen bir harita çıkar.
    static func layout(seed: Int, labels: [SIMD2<Double>], heroes: [SIMD2<Double>], area: SIMD2<Double>) -> [SIMD2<Double>] {
        guard !labels.isEmpty else { return [] }
        let half = area / 2
        let pad = max(labels.map(\.y).max() ?? 0, 1) * 0.4
        let reach = (area.x * area.y).squareRoot()
        /// Yazı kutusu (merkez, yarı boyut): yıldızın altında.
        func box(_ node: SIMD2<Double>, _ size: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>) {
            let labelHeight = labels.map(\.y).max() ?? size.y
            return (node + SIMD2(0, labelHeight * labelGap + size.y / 2), size / 2)
        }
        /// İki kutu arasındaki açıklık (pozitif: ayrık).
        func clearance(_ a: (SIMD2<Double>, SIMD2<Double>), _ b: (SIMD2<Double>, SIMD2<Double>)) -> Double {
            let d = abs(a.0 - b.0) - (a.1 + b.1)
            return max(d.x, d.y)
        }
        func inside(_ p: SIMD2<Double>, _ i: Int) -> SIMD2<Double> {
            let w = min(max(labels[i].x, heroes[i].x * 0.6) / 2, half.x * 0.9)
            let top = -half.y + heroes[i].y * 0.35
            let bottom = max(half.y - heroes[i].y - labels[i].y * labelGap, top)
            return SIMD2(min(max(p.x, -half.x + w), half.x - w), min(max(p.y, top), bottom))
        }
        var positions = [inside(SIMD2((hash(seed, 0, 1) - 0.5) * area.x * 0.5, (hash(seed, 0, 2) - 0.5) * area.y * 0.4), 0)]
        for i in 1..<labels.count {
            let previous = positions[i - 1]
            var best = previous, bestScore = -Double.infinity
            var spread: (SIMD2<Double>, Double)?
            for k in 0..<24 {
                let angle = 2 * Double.pi * hash(seed, i * 64 + k, 3)
                let distance = reach * (0.18 + 0.22 * hash(seed, i * 64 + k, 4))
                let candidate = inside(previous + SIMD2(cos(angle), sin(angle) * 0.75) * distance, i)
                let mine = box(candidate, heroes[i])
                var score = Double.infinity
                for j in 0..<i { score = min(score, clearance(mine, box(positions[j], labels[j]))) }
                // Yıldızlar da birbirine çok yakın olmasın (çizgi görünsün).
                for j in 0..<i { score = min(score, simd_length(candidate - positions[j]) - pad * 2) }
                if score > bestScore { best = candidate; bestScore = score }
                if score >= pad {
                    // Boşluk bir eşiğe kadar ödüllendirilir: yeterince açık her aday eşit (ilk rastgele olan), böylece
                    // ağ kenarlara dizilmez.
                    let room = min(positions.map { simd_length(candidate - $0) }.min() ?? 0, reach * 0.3)
                    if room > spread?.1 ?? -1 { spread = (candidate, room) }
                }
            }
            positions.append(spread?.0 ?? best)
        }
        return positions
    }
}

/// Takımyıldızın bir andaki durumu (saf: aynı zaman aynı görüntü).
enum ConstellationState {
    /// Kümedeki bir kelime.
    struct Word: Equatable {
        var line: Int
        var word: Int
    }

    struct Node: Equatable {
        /// Küme sırasındaki yeri (`Frame.words` indeksi).
        var index: Int
        /// 1: aktif boy; geride kalınca etiket ölçeğine iner.
        var scale: Double
        var opacity: Double
        var isActive: Bool
    }

    struct Edge: Equatable {
        var from: Int
        var to: Int
        /// 0…1: çizginin önceki yıldızdan uzama oranı.
        var grow: Double
        var opacity: Double
    }

    struct Reticle: Equatable {
        var from: Int
        var to: Int
        /// 0…1: öncekinden yeni yıldıza kayma (yay, biraz aşabilir).
        var progress: Double
        var opacity: Double
    }

    struct Frame: Equatable {
        var cluster: Int
        /// Kümenin bütün kelimeleri (yerleşim hepsine göre yapılır; yalnız başlamışlar çizilir).
        var words: [Word]
        var nodes: [Node]
        var edges: [Edge]
        var reticle: Reticle?
    }

    static let shrinkResponse = 0.3
    static let reticleResponse = 0.35
    static let reticleDamping = 0.8
    static let edgeGrow = 0.16
    /// Etiket opaklığı: odaktaki satır, önceki satırlar.
    static let currentLineOpacity = 0.8
    static let earlierLineOpacity = 0.6
    static let edgeOpacity = 0.45
    static let exitDuration = 0.5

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

    /// Satır sonu kelimesi çapa: etiketi daha büyük kalır.
    static func labelScale(line: LyricLine, word: Int) -> Double {
        word == line.words.count - 1 ? ConstellationLayout.anchorScale : ConstellationLayout.labelScale
    }

    /// Bu anda çizilecek kümeler: odaktaki satırın kümesi ve (yeni kümenin ilk 500 ms'inde) sönen önceki küme.
    static func frames(lines: [LyricLine], clusters: [Int], time: TimeInterval, reduceMotion: Bool) -> [Frame] {
        guard let current = FocusStack.currentLine(lines, time: time), clusters.indices.contains(current) else { return [] }
        let cluster = clusters[current]
        var result: [Frame] = []
        if let first = clusters.firstIndex(of: cluster), first > 0 {
            let elapsed = time - FocusStack.start(of: lines[first])
            let limit = reduceMotion ? 0.24 : exitDuration
            if elapsed < limit, let old = frame(cluster: cluster - 1, lines: lines, clusters: clusters, time: time,
                                               reduceMotion: reduceMotion, exitFade: 1 - elapsed / limit) {
                result.append(old)
            }
        }
        if let frame = frame(cluster: cluster, lines: lines, clusters: clusters, time: time, reduceMotion: reduceMotion,
                             exitFade: nil) {
            result.append(frame)
        }
        return result
    }

    static func frame(cluster: Int, lines: [LyricLine], clusters: [Int], time: TimeInterval, reduceMotion: Bool,
                      exitFade: Double?) -> Frame? {
        var words: [Word] = []
        for (i, c) in clusters.enumerated() where c == cluster {
            words += lines[i].words.indices.map { Word(line: i, word: $0) }
        }
        func timing(_ w: Word) -> LyricWord { lines[w.line].words[w.word] }
        let started = exitFade == nil ? words.prefix { timing($0).start <= time }.count : words.count
        guard started > 0 else { return nil }
        let fade = exitFade ?? 1
        let activeLine = words[started - 1].line
        var nodes: [Node] = []
        for i in 0..<started {
            let w = words[i]
            let target = labelScale(line: lines[w.line], word: w.word)
            let shrink: Double
            if i < started - 1 {
                shrink = reduceMotion ? 1 : spring(time - timing(words[i + 1]).start, response: shrinkResponse, damping: 0.9)
            } else {
                shrink = exitFade == nil ? 0 : 1
            }
            let ramp = exitFade == nil
                ? min(max((time - timing(w).start) / appearDuration(timing(w), reduceMotion: reduceMotion), 0), 1) : 1
            let rest = w.line == activeLine ? currentLineOpacity : earlierLineOpacity
            nodes.append(Node(index: i, scale: 1 + (target - 1) * shrink, opacity: (1 + (rest - 1) * shrink) * ramp * fade,
                              isActive: exitFade == nil && i == started - 1))
        }
        var edges: [Edge] = []
        for i in 1..<max(started, 1) {
            let elapsed = time - timing(words[i]).start
            let grow = reduceMotion || exitFade != nil ? 1 : FocusStack.easeOut(elapsed / edgeGrow)
            let ramp = reduceMotion && exitFade == nil ? min(max(elapsed / 0.24, 0), 1) : 1
            edges.append(Edge(from: i - 1, to: i, grow: grow, opacity: edgeOpacity * ramp * fade))
        }
        var reticle: Reticle?
        if exitFade == nil {
            let active = started - 1
            let elapsed = time - timing(words[active]).start
            let progress = active == 0 || reduceMotion ? 1 : spring(elapsed, response: reticleResponse, damping: reticleDamping)
            let opacity = active == 0 || reduceMotion ? min(max(elapsed / 0.24, 0), 1) : 1
            reticle = Reticle(from: max(active - 1, 0), to: active, progress: progress, opacity: opacity)
        }
        return Frame(cluster: cluster, words: words, nodes: nodes, edges: edges, reticle: reticle)
    }
}

/// MSL `ShapeUniforms` ile birebir (Takımyıldız: çizgi, yıldız, nişangâh).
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
    /// Takımyıldız (M7S-T3): kümenin yerleşimi bir kez hesaplanır (`ConstellationLayout`, önbellekte), kare başına durum
    /// (`ConstellationState`) çizgileri, yıldızları, etiketleri ve nişangâhı verir. Kelimeler Odak/Kolaj ile aynı
    /// boşluklu dokudan aktif boyda rasterleştirilir; etiketler mip düzeyinden küçülür.
    func encodeConstellation(_ encoder: MTLRenderCommandEncoder, frameUniforms: LyricsFrameUniforms, timeline: LyricsTimeline,
                             frame: LyricsFrame, colors: LyricsColors, appearance: LyricsAppearance, pixels: SIMD2<Float>,
                             scale: CGFloat, icons: LyricsIconSet?) {
        let lines = timeline.lines
        let heroScale = ConstellationLayout.heroScale
        let rasterScale = scale * Self.focusSupersample
        let key = CacheKey(trackID: timeline.document.trackID, lineCount: lines.count, fontSize: appearance.fontSize * heroScale,
                           maxWidth: appearance.maxWidth * heroScale, scale: rasterScale,
                           fontFamily: appearance.fontFamily, fontWeight: appearance.fontWeight)
        let area = SIMD2(min(pixels.x, Float(appearance.maxWidth * scale)) * 0.94, pixels.y * 0.82)
        if constellationCache.key != key || constellationCache.size != pixels {
            let labelHeight = Double(appearance.fontSize * heroScale * scale) * 1.15 * ConstellationLayout.labelScale
            let capacity = ConstellationLayout.capacity(area: SIMD2<Double>(area), labelHeight: labelHeight)
            constellationCache = (key, pixels, ConstellationLayout.clusters(lines, maxNodes: capacity), [:])
        }
        let frames = ConstellationState.frames(lines: lines, clusters: constellationCache.clusters, time: frame.time,
                                               reduceMotion: appearance.reduceMotion)
        guard !frames.isEmpty else { return }
        let iconSet = icons?.trackID == timeline.document.trackID ? icons : nil
        let toView = Float(scale / rasterScale)
        let areaCenter = pixels / 2
        let lyric = SIMD4(colors.lyric.float, 1), highlight = SIMD4(colors.highlight.float, 1)
        let thickness = Float(1.1 * scale)
        let starRadius = Float(2.2 * scale)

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
            // Kümenin satırlarının dokuları ve kelime kutuları (aktif boyda, görünüm pikseli).
            var entries: [Int: (raster: LyricLineRaster, pad: Float, texture: MTLTexture)] = [:]
            for line in Set(state.words.map(\.line)) {
                entries[line] = isolatedWords(at: line, lines: lines, appearance: appearance, key: key)
            }
            func heroSize(_ w: ConstellationState.Word) -> SIMD2<Float> {
                guard let e = entries[w.line], e.raster.words.indices.contains(w.word) else { return .zero }
                let r = e.raster.words[w.word]
                return SIMD2((r.x1 - r.x0), e.raster.rowHeight - e.pad * 2) * toView
            }
            let heroes = state.words.map(heroSize)
            let layout: [SIMD2<Double>]
            if let cached = constellationCache.entries[state.cluster] {
                layout = cached
            } else {
                let labels = state.words.map { w in
                    SIMD2<Double>(heroSize(w)) * ConstellationState.labelScale(line: lines[w.line], word: w.word)
                }
                layout = ConstellationLayout.layout(seed: state.cluster, labels: labels, heroes: heroes.map { SIMD2<Double>($0) },
                                                    area: SIMD2<Double>(area))
                constellationCache.entries[state.cluster] = layout
            }
            guard layout.count == state.words.count else { continue }
            let labelHeight = (heroes.map(\.y).max() ?? 0) * Float(ConstellationLayout.labelScale)
            let scales = Dictionary(uniqueKeysWithValues: state.nodes.map { ($0.index, Float($0.scale)) })
            func star(_ i: Int) -> SIMD2<Float> { areaCenter + SIMD2(Float(layout[i].x), Float(layout[i].y)) }
            /// Yazının merkezi: yıldızın altında; ekrandan taşan büyük yazı yatayda içeri kaydırılır.
            func textCenter(_ i: Int) -> SIMD2<Float> {
                let size = heroes[i] * (scales[i] ?? 1)
                var c = star(i) + SIMD2(0, labelHeight * Float(ConstellationLayout.labelGap) + size.y / 2)
                c.x = min(max(c.x, size.x / 2 + 4), pixels.x - size.x / 2 - 4)
                return c
            }

            // Çizgiler: yıldızdan yıldıza (yazıların üstünden geçebilir; ince ve soluk).
            encoder.setRenderPipelineState(shapePipeline)
            let lineColor = SIMD4(colors.lyric.float, 1)
            for edge in state.edges {
                let a = star(edge.from), b = star(edge.to)
                let length = simd_length(b - a)
                guard length > starRadius * 3 else { continue }
                let u = (b - a) / length
                let start = a + u * starRadius * 1.6
                let end = a + u * (starRadius * 1.6 + (length - starRadius * 3.2) * Float(edge.grow))
                drawShape(LyricsShapeUniforms(a: start, b: end, thickness: thickness, opacity: Float(edge.opacity), color: lineColor))
            }
            // Yıldızlar (aktif olanınki nişangâhın içinde).
            for node in state.nodes where !node.isActive {
                let p = star(node.index)
                drawShape(LyricsShapeUniforms(a: p, b: p, thickness: starRadius * 2, opacity: Float(node.opacity) * 1.2,
                                              color: lineColor))
            }

            // Kelimeler.
            encoder.setRenderPipelineState(wordPipeline)
            for node in state.nodes {
                let w = state.words[node.index]
                guard let e = entries[w.line], e.raster.words.indices.contains(w.word) else { continue }
                let r = e.raster.words[w.word]
                let y0 = Float(r.row) * e.raster.rowHeight
                let box = SIMD2(r.x1 - r.x0 + e.pad * 2, e.raster.rowHeight) * toView * Float(node.scale)
                var u = LyricsWordUniforms(
                    center: textCenter(node.index), size: box, uvRect: SIMD4(r.x0 - e.pad, y0, r.x1 + e.pad, y0 + e.raster.rowHeight),
                    textureSize: SIMD2(Float(e.raster.width), Float(e.raster.height)), opacity: Float(node.opacity),
                    color: lyric, glowColor: highlight)
                if node.isActive, !appearance.reduceMotion { u.glow = 0.25 }
                encoder.setFragmentTexture(e.texture, index: 0)
                encoder.setVertexBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&u, length: MemoryLayout<LyricsWordUniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

                guard let icon = iconSet?.icons(forLine: w.line).first(where: { $0.wordIndex == w.word }) else { continue }
                let side = Float(LyricLineRaster.iconSide(fontSize: appearance.fontSize * heroScale, scale: scale)) * Float(node.scale)
                guard side >= 4, let image = iconTextures.texture(for: icon, side: max(Int(side.rounded()), 8)) else { continue }
                let elapsed = frame.time - lines[w.line].words[w.word].start
                let pop = appearance.reduceMotion || !node.isActive ? 1 : IconPop.popScale(elapsed) / IconPop.activeScale
                let textWidth = (r.x1 - r.x0) * toView * Float(node.scale)
                iconDraws.append((LyricsIconUniforms(
                    center: textCenter(node.index) + SIMD2(textWidth / 2 + side * 0.25 + side / 2, 0), size: SIMD2(side, side),
                    expand: 0, opacity: Float(node.opacity), scale: Float(pop), isTemplate: image.isTemplate ? 1 : 0,
                    tint: node.isActive ? highlight : lyric), image.texture))
            }

            // Nişangâh: aktif yıldızın üstünde; öncekinden yeni yıldıza yayla kayar.
            if let reticle = state.reticle {
                let radius = (heroes.map(\.y).max() ?? 0) * 0.32
                let p = star(reticle.from) + (star(reticle.to) - star(reticle.from)) * Float(reticle.progress)
                encoder.setRenderPipelineState(shapePipeline)
                drawShape(LyricsShapeUniforms(a: p, b: p, thickness: thickness, radius: radius, opacity: Float(reticle.opacity),
                                              mode: 1, color: SIMD4(colors.lyric.float, 0.8), accent: highlight))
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
