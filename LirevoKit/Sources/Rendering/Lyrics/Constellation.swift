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
    /// Etiketin yıldızın altında başladığı pay (etiket yüksekliği oranı); etiket yıldızın sağ altında, sol kenarı
    /// yıldızın biraz solunda (`labelLead`).
    static let labelGap = 0.35
    static let labelLead = 0.35
    /// İşaretçi (çember + yıldız) yarıçapı, aktif sıra yüksekliği oranı; aktif kelime çemberin sağ altına çekilir.
    static let markerRadius = 0.42
    static let markerClearance = 0.7
    /// Ek bağlantı: ardışık olmayan yakın bir yıldıza (takımyıldız şekli), olasılık ve yıldız başına en çok çizgi.
    static let linkChance = 0.45
    static let maxDegree = 3

    struct Link: Equatable {
        var from: Int
        var to: Int
    }

    struct Result: Equatable {
        /// Yıldızlar (alan merkezine göre piksel).
        var positions: [SIMD2<Double>]
        /// Ana zincirin dışındaki ek bağlantılar (`to` yıldızı doğunca çizilir).
        var links: [Link]
    }

    /// Yazı merkezinin yıldıza göre yeri: sağ altta. `grow` 0 (etiket) … 1 (aktif): aktif kelime işaretçi çemberinin
    /// dışına çekilir.
    static func textOffset(size: SIMD2<Double>, labelHeight: Double, markerRadius: Double, grow: Double) -> SIMD2<Double> {
        let extra = markerRadius * markerClearance * grow
        return SIMD2(size.x / 2 - labelHeight * labelLead + extra, labelHeight * labelGap + size.y / 2 + extra)
    }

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
    /// - `labels`: etiket boyutları; `heroes`: aynı kelimenin aktif boydaki boyutu (piksel). Yazı yıldızın sağ altında
    ///   (`textOffset`).
    /// - Her düğüm bir öncekinden rastgele yönde, alanın boyutuyla orantılı uzaklıkta denenir (24 aday, kümeden
    ///   türetilmiş tohumla). Aktif boydaki yazısı önceki etiketlere değmeyen adaylardan önceki yıldızlara en uzak olanı
    ///   seçilir (bir eşiğe kadar; ağ alanın boş kısımlarına yayılır ama kenarlara dizilmez); hiçbiri değmeden sığmıyorsa
    ///   en açık olanı. Böylece çizgiler uzun ve kesişen, etiketler birbirine binmeyen bir harita çıkar.
    /// - Ek bağlantılar: üçüncü yıldızdan sonra her yıldız %45 olasılıkla ardışık olmayan en yakın yıldıza (alanın
    ///   boyutuna göre yakınsa) bağlanır; yıldız başına en çok 3 çizgi. Üçgenler ve kapalı şekiller takımyıldız görüntüsü
    ///   verir; okuma sırasını parlak ana zincir ve işaretçi taşır.
    static func layout(seed: Int, labels: [SIMD2<Double>], heroes: [SIMD2<Double>], area: SIMD2<Double>) -> Result {
        guard !labels.isEmpty else { return Result(positions: [], links: []) }
        let half = area / 2
        let labelHeight = max(labels.map(\.y).max() ?? 0, 1)
        let pad = labelHeight * 0.4
        let reach = (area.x * area.y).squareRoot()
        /// Yazı kutusu (merkez, yarı boyut): yıldızın sağ altında; aktif boyda işaretçinin dışında.
        func box(_ node: SIMD2<Double>, _ size: SIMD2<Double>, active: Bool) -> (SIMD2<Double>, SIMD2<Double>) {
            let radius = (heroes.map(\.y).max() ?? size.y) * markerRadius
            return (node + textOffset(size: size, labelHeight: labelHeight, markerRadius: radius, grow: active ? 1 : 0), size / 2)
        }
        /// İki kutu arasındaki açıklık (pozitif: ayrık).
        func clearance(_ a: (SIMD2<Double>, SIMD2<Double>), _ b: (SIMD2<Double>, SIMD2<Double>)) -> Double {
            let d = abs(a.0 - b.0) - (a.1 + b.1)
            return max(d.x, d.y)
        }
        func inside(_ p: SIMD2<Double>, _ i: Int) -> SIMD2<Double> {
            let radius = heroes[i].y * markerRadius
            let w = min(max(labels[i].x, heroes[i].x * 0.6), area.x * 0.9)
            let left = -half.x + max(labelHeight * labelLead, radius) + 4
            let right = max(half.x - w + labelHeight * labelLead - radius * markerClearance, left)
            let top = -half.y + radius
            let bottom = max(half.y - heroes[i].y - labelHeight * labelGap - radius * markerClearance, top)
            return SIMD2(min(max(p.x, left), right), min(max(p.y, top), bottom))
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
                let mine = box(candidate, heroes[i], active: true)
                var score = Double.infinity
                for j in 0..<i { score = min(score, clearance(mine, box(positions[j], labels[j], active: false))) }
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
        var degree = [Int](repeating: 0, count: positions.count)
        for i in positions.indices.dropFirst() { degree[i] += 1; degree[i - 1] += 1 }
        var links: [Link] = []
        for i in positions.indices.dropFirst(2) where hash(seed, i, 5) < linkChance && degree[i] < maxDegree {
            let near = (0..<(i - 1)).filter { degree[$0] < maxDegree && simd_length(positions[$0] - positions[i]) < reach * 0.45 }
            guard let j = near.min(by: { simd_length(positions[$0] - positions[i]) < simd_length(positions[$1] - positions[i]) })
            else { continue }
            links.append(Link(from: j, to: i))
            degree[i] += 1
            degree[j] += 1
        }
        return Result(positions: positions, links: links)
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
            let layout: ConstellationLayout.Result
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
            guard layout.positions.count == state.words.count else { continue }
            let heroHeight = heroes.map(\.y).max() ?? 0
            let labelHeight = Double(heroHeight) * ConstellationLayout.labelScale
            let markerRadius = heroHeight * Float(ConstellationLayout.markerRadius)
            let scales = Dictionary(uniqueKeysWithValues: state.nodes.map { ($0.index, $0.scale) })
            func star(_ i: Int) -> SIMD2<Float> {
                areaCenter + SIMD2(Float(layout.positions[i].x), Float(layout.positions[i].y))
            }
            /// Yazının merkezi: yıldızın sağ altında, büyüdükçe işaretçinin dışına; ekrandan taşan büyük yazı yatayda içeri
            /// kaydırılır.
            func textCenter(_ i: Int) -> SIMD2<Float> {
                let scale = scales[i] ?? 1
                let size = SIMD2<Double>(heroes[i]) * scale
                let grow = max(0, (scale - ConstellationLayout.labelScale) / (1 - ConstellationLayout.labelScale))
                let offset = ConstellationLayout.textOffset(size: size, labelHeight: labelHeight,
                                                            markerRadius: Double(markerRadius), grow: min(grow, 1))
                var c = star(i) + SIMD2(Float(offset.x), Float(offset.y))
                c.x = min(max(c.x, Float(size.x) / 2 + 4), pixels.x - Float(size.x) / 2 - 4)
                return c
            }

            // Çizgiler: yıldızdan yıldıza (yazıların üstünden geçebilir; ince ve soluk).
            encoder.setRenderPipelineState(shapePipeline)
            let lineColor = SIMD4(colors.lyric.float, 1)
            // Ek bağlantılar ana zincirle aynı anda uzar, daha soluk.
            let grows = Dictionary(uniqueKeysWithValues: state.edges.map { ($0.to, $0) })
            let extra = layout.links.compactMap { link in
                grows[link.to].map { ConstellationState.Edge(from: link.from, to: link.to, grow: $0.grow, opacity: $0.opacity * 0.55) }
            }
            for edge in extra + state.edges {
                let a = star(edge.from), b = star(edge.to)
                let length = simd_length(b - a)
                guard length > starRadius * 3 else { continue }
                let u = (b - a) / length
                let start = a + u * starRadius * 1.6
                let end = a + u * (starRadius * 1.6 + (length - starRadius * 3.2) * Float(edge.grow))
                drawShape(LyricsShapeUniforms(a: start, b: end, thickness: thickness, opacity: Float(edge.opacity), color: lineColor))
            }
            // Küçük yıldızlar (aktif olanınki işaretçinin içinde): kısa ışınlı dört köşeli, hafif haleli.
            for node in state.nodes where !node.isActive {
                let p = star(node.index)
                drawShape(LyricsShapeUniforms(a: p, b: p, thickness: thickness, radius: starRadius * 3.6,
                                              opacity: min(Float(node.opacity) * 1.25, 1), mode: 2, color: lineColor,
                                              accent: SIMD4(colors.highlight.float, 0.35)))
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

            // İşaretçi: aktif yıldızda ince çember ve uzun ışınlı dört köşeli yıldız; öncekinden yeni yıldıza yayla kayar.
            if let reticle = state.reticle {
                let radius = markerRadius
                let p = star(reticle.from) + (star(reticle.to) - star(reticle.from)) * Float(reticle.progress)
                encoder.setRenderPipelineState(shapePipeline)
                drawShape(LyricsShapeUniforms(a: p, b: p, thickness: thickness, radius: radius, opacity: Float(reticle.opacity),
                                              mode: 1, color: SIMD4(colors.lyric.float, 1), accent: SIMD4(colors.highlight.float, 0.5)))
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
