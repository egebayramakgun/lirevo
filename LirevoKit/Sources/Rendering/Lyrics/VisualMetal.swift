// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import Metal
import simd

/// Visual stilin Metal yolu (M8-T1, kullanıcı kararı 2026-12-19: görünüm aynı kalıyorsa her stil Metal'de).
///
/// SwiftUI `VisualLyricsView` ile aynı düzen: ortada odak satırı (dengeli sıralar, kelime kelime dolgu, simge kelimenin
/// hemen sağında), altında %72 boyda ikincil renkte sonraki satır, aralarında 0,35 × punto. Satır geçişi: eski grup
/// 0,12 sn'de yukarı (0,4 × punto) kayıp söner, yeni grup ondan sonra 0,6 × punto aşağıdan yayla (0,4 / 0,9) gelir;
/// Hareketi Azalt'ta yalnız opaklık. SwiftUI yolu yedek olarak kalır (Metal yoksa).
enum VisualMetalLayout {
    static let removal = 0.12
    static let nextScale: CGFloat = LyricsAppearance.nextLineScale
    static let groupSpacing: CGFloat = 0.35
    /// SwiftUI metni koyu zeminde biraz daha dolgun çiziyor; kaplama eğrisiyle eşlenir.
    static let coverageGamma: Float = 0.8

    /// Odağın değiştiği andan beri geçen süreye göre (opaklık, dikey kayma × punto) — eski ve yeni grup için.
    static func transition(elapsed e: Double, reduceMotion: Bool) -> (old: (alpha: Double, offset: Double)?, new: (alpha: Double, offset: Double)) {
        let old: (Double, Double)? = e < removal
            ? (1 - pow(e / removal, 2), reduceMotion ? 0 : -0.4 * pow(e / removal, 2)) : nil
        guard e >= removal else { return (old, (0, reduceMotion ? 0 : 0.6)) }
        let t = e - removal
        if reduceMotion { return (old, (FocusStack.easeOut(t / 0.2), 0)) }
        let s = ConstellationState.spring(t, response: 0.4, damping: 0.9)
        return (old, (min(max(s, 0), 1), 0.6 * (1 - s)))
    }
}

extension LyricsMetalRenderer {
    /// Visual stil: odak satırı (simgeler satır içinde) + sonraki satır.
    func encodeVisual(_ encoder: MTLRenderCommandEncoder, frameUniforms: LyricsFrameUniforms, timeline: LyricsTimeline,
                      frame: LyricsFrame, colors: LyricsColors, appearance: LyricsAppearance, pixels: SIMD2<Float>,
                      scale: CGFloat, icons: LyricsIconSet?) {
        let lines = timeline.lines
        guard let focus = frame.focusLineIndex(), lines.indices.contains(focus) else { return }
        let iconSet = icons?.trackID == timeline.document.trackID ? icons : nil
        let key = CacheKey(trackID: timeline.document.trackID, lineCount: lines.count, fontSize: appearance.fontSize,
                           maxWidth: appearance.maxWidth, scale: scale, fontFamily: appearance.fontFamily,
                           fontWeight: appearance.fontWeight)
        if visualCache.key != key { visualCache = (key, [:], [:]) }
        let fs = Float(appearance.fontSize * scale)

        var frameUniforms = frameUniforms
        frameUniforms.lensRadius = .zero
        frameUniforms.lensPower = 0
        encoder.setRenderPipelineState(fisheyePipeline)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<LyricsFrameUniforms>.stride, index: 0)

        let lyric = SIMD4(colors.lyric.float, 1), highlight = SIMD4(colors.highlight.float, 1)
        let secondary = SIMD4(colors.secondary.float, 1)
        var iconDraws: [(uniforms: LyricsIconUniforms, texture: MTLTexture)] = []

        func focusRaster(_ index: Int) -> (raster: LyricLineRaster, texture: MTLTexture, icons: [LineIcon]) {
            let lineIcons = (iconSet?.icons(forLine: index) ?? []).sorted { $0.wordIndex < $1.wordIndex }
            let inline = lineIcons.map(\.wordIndex)
            if let cached = visualCache.focus[index], cached.inline == inline { return (cached.raster, cached.texture, lineIcons) }
            let raster = LyricLineRaster.make(lines[index], fontSize: appearance.fontSize, maxWidth: appearance.maxWidth,
                                              scale: scale, inlineIcons: inline, appearance: appearance)
            let texture = makeTexture(raster)
            if visualCache.focus.count > 8 { visualCache.focus = visualCache.focus.filter { abs($0.key - index) <= 2 } }
            visualCache.focus[index] = (raster, texture, inline)
            return (raster, texture, lineIcons)
        }
        func nextRaster(_ index: Int) -> (raster: LyricLineRaster, texture: MTLTexture) {
            if let cached = visualCache.next[index] { return cached }
            var plain = lines[index]
            plain.words = []                             // sonraki satır düz metin (kelime durumu yok)
            let raster = LyricLineRaster.make(plain, fontSize: appearance.fontSize * VisualMetalLayout.nextScale,
                                              maxWidth: appearance.maxWidth, scale: scale, appearance: appearance)
            let texture = makeTexture(raster)
            if visualCache.next.count > 8 { visualCache.next = visualCache.next.filter { abs($0.key - index) <= 2 } }
            visualCache.next[index] = (raster, texture)
            return (raster, texture)
        }
        func contentHeight(_ r: LyricLineRaster) -> Float { Float(r.rows) * r.rowHeight }

        /// Bir grup (odak + sonraki satır), `alpha` opaklık ve `offset` × punto dikey kaymayla.
        func drawGroup(_ index: Int, alpha: Double, offset: Double) {
            guard alpha > 0.002 else { return }
            let f = focusRaster(index)
            let next = index + 1 < lines.count ? nextRaster(index + 1) : nil
            let gap = Float(VisualMetalLayout.groupSpacing) * fs
            let focusH = contentHeight(f.raster)
            let groupH = focusH + (next.map { gap + contentHeight($0.raster) } ?? 0)
            let top = (pixels.y - groupH) / 2 + Float(offset) * fs
            let isActive = frame.lineIndex == index

            var u = LyricsLineUniforms(
                center: SIMD2(pixels.x / 2, top + focusH / 2), size: SIMD2(Float(f.raster.width), Float(f.raster.height)),
                textureSize: SIMD2(Float(f.raster.width), Float(f.raster.height)), expand: 0, opacity: Float(alpha), state: 0,
                rowTop: f.raster.rowTop, rowHeight: f.raster.rowHeight, pastAlpha: 1, futureAlpha: 1,
                lyric: lyric, highlight: highlight, secondary: secondary)
            Self.applyState(&u, line: lines[index], index: index, raster: f.raster, frame: frame)
            u.coverageGamma = VisualMetalLayout.coverageGamma
            // Visual: estimated dolgu kelime genişliğinin %35'i, exact keskin (SwiftUI FillMask ile aynı).
            encoder.setVertexBytes(&u, length: MemoryLayout<LyricsLineUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<LyricsLineUniforms>.stride, index: 1)
            encoder.setFragmentTexture(f.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            if let next {
                let nextH = contentHeight(next.raster)
                var n = LyricsLineUniforms(
                    center: SIMD2(pixels.x / 2, top + focusH + gap + nextH / 2),
                    size: SIMD2(Float(next.raster.width), Float(next.raster.height)),
                    textureSize: SIMD2(Float(next.raster.width), Float(next.raster.height)), expand: 0, opacity: Float(alpha),
                    state: 1, rowTop: next.raster.rowTop, rowHeight: next.raster.rowHeight, pastAlpha: 1, futureAlpha: 1,
                    lyric: lyric, highlight: highlight, secondary: secondary)
                n.coverageGamma = VisualMetalLayout.coverageGamma
                encoder.setVertexBytes(&n, length: MemoryLayout<LyricsLineUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&n, length: MemoryLayout<LyricsLineUniforms>.stride, index: 1)
                encoder.setFragmentTexture(next.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }

            // Simgeler: kelimenin sağındaki yuvada; söylenmeden ikincil renkte küçük ve soluk (WordIconView ile aynı).
            for (slot, icon) in zip(f.raster.icons, f.icons) {
                let side = slot.x1 - slot.x0
                guard side >= 4, let image = iconTextures.texture(for: icon, side: max(Int(side.rounded()), 8)) else { continue }
                let pop = IconPop.state(icon, line: lines[index], lineIndex: index, frame: frame, inFocus: true,
                                        reduceMotion: appearance.reduceMotion)
                let pending = pop.opacity == 0
                let color = pending ? secondary : (isActive ? highlight : lyric)
                let iconScale = pending ? 0.85 : pop.scale
                let iconOpacity = pending ? 0.35 : pop.opacity
                let slotCenter = SIMD2((slot.x0 + slot.x1) / 2, f.raster.rowTop + (Float(slot.row) + 0.5) * f.raster.rowHeight)
                let offsetInTexture = slotCenter - SIMD2(Float(f.raster.width), Float(f.raster.height)) / 2
                iconDraws.append((LyricsIconUniforms(
                    center: u.center + offsetInTexture, size: SIMD2(side, side), expand: 0,
                    opacity: Float(iconOpacity * alpha), scale: Float(iconScale), isTemplate: image.isTemplate ? 1 : 0,
                    tint: color), image.texture))
            }
        }

        let elapsed = frame.time - FisheyeScroll.focusStart(lines, focus)
        let t = VisualMetalLayout.transition(elapsed: elapsed, reduceMotion: appearance.reduceMotion)
        if let old = t.old, focus > 0 { drawGroup(focus - 1, alpha: old.alpha, offset: old.offset) }
        drawGroup(focus, alpha: t.new.alpha, offset: t.new.offset)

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
