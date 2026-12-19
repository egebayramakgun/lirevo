// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Lyrics
import SwiftUI

/// Sözlerin üç renk rolü (docs/ui_ux_brief.md §9): `lyric` geçmiş kelimeler, `highlight` aktif kelime, `secondary`
/// gelecek kelimeler ve sonraki satır. sRGB 0…1.
public struct LyricsColors: Sendable, Equatable {
    public var lyric: SIMD3<Double>
    public var highlight: SIMD3<Double>
    public var secondary: SIMD3<Double>

    public init(lyric: SIMD3<Double>, highlight: SIMD3<Double>, secondary: SIMD3<Double>) {
        self.lyric = lyric
        self.highlight = highlight
        self.secondary = secondary
    }

    /// Palet gelmeden önce: beyaz, sıcak pembe, gri.
    public static let fallback = LyricsColors(lyric: SIMD3(0.96, 0.96, 0.97), highlight: SIMD3(1, 0.42, 0.6),
                                              secondary: SIMD3(0.56, 0.56, 0.58))

    static func color(_ c: SIMD3<Double>) -> Color { Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: 1) }
}

/// Söz yazı tipi ailesi (sahnedeki `lyrics.font`, docs/ui_ux_brief.md §6.2).
public enum LyricsFontFamily: String, Sendable, CaseIterable {
    case sfProDisplay, sfProRounded, newYork, sfMono

    var design: Font.Design {
        switch self {
        case .sfProDisplay: .default
        case .sfProRounded: .rounded
        case .newYork: .serif
        case .sfMono: .monospaced
        }
    }

    var systemDesign: NSFontDescriptor.SystemDesign {
        switch self {
        case .sfProDisplay: .default
        case .sfProRounded: .rounded
        case .newYork: .serif
        case .sfMono: .monospaced
        }
    }
}

/// Söz yazı ağırlığı (sahnedeki `lyrics.weight`).
public enum LyricsFontWeight: String, Sendable, CaseIterable {
    case regular, medium, semibold, bold, heavy

    var swiftUI: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }

    var appKit: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }
}

/// Söz görünümünün ayarları (docs/backend_schema.md §4 `lyrics`, docs/ui_ux_brief.md §7.2).
public struct LyricsAppearance: Sendable, Equatable {
    /// Ana satırın punto değeri (masaüstü L = 44 pt).
    public var fontSize: CGFloat
    /// Satır en çok bu genişlikte (ekranın %70'i).
    public var maxWidth: CGFloat
    /// Metnin arkasındaki koyu yumuşak gölge (masaüstü %35).
    public var scrimOpacity: Double
    public var reduceMotion: Bool
    public var fontFamily: LyricsFontFamily
    public var fontWeight: LyricsFontWeight

    public init(fontSize: CGFloat = 44, maxWidth: CGFloat = 1000, scrimOpacity: Double = 0.35, reduceMotion: Bool = false,
                fontFamily: LyricsFontFamily = .sfProRounded, fontWeight: LyricsFontWeight = .semibold) {
        self.fontSize = fontSize
        self.maxWidth = maxWidth
        self.scrimOpacity = scrimOpacity
        self.reduceMotion = reduceMotion
        self.fontFamily = fontFamily
        self.fontWeight = fontWeight
    }

    /// Masaüstü punto değeri boyut seçimine göre (S/M/L/XL; L = 44 pt, docs/ui_ux_brief.md §7.2).
    public static func fontSize(forSize size: String) -> CGFloat {
        switch size {
        case "S": 32
        case "M": 38
        case "XL": 54
        default: 44
        }
    }

    /// Bu görünümün SwiftUI yazı tipi.
    public func font(_ size: CGFloat) -> Font { .system(size: size, weight: fontWeight.swiftUI, design: fontFamily.design) }

    /// Bu görünümün AppKit yazı tipi (Metal satır dokuları).
    public func nsFont(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: fontWeight.appKit)
        guard fontFamily != .sfProDisplay, let descriptor = base.fontDescriptor.withDesign(fontFamily.systemDesign) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// Sonraki satırın ana satıra oranı.
    static let nextLineScale: CGFloat = 0.72
    /// Satır aralığı 1,15.
    static let lineSpacing: CGFloat = 0.15

    /// Pencerenin bu ayarlarla ihtiyaç duyduğu yükseklik (iki satırlık ana satır + sonraki satır + boşluk).
    public var contentHeight: CGFloat { fontSize * (2 * 1.15 + Self.nextLineScale * 1.15 + 1.2) }

    /// Stile göre pencere içeriği yüksekliği. Fisheye ve Ship: merkez satır iki sıra + iki yanda solan satırlar.
    public func contentHeight(for style: LyricsStyle) -> CGFloat {
        switch style {
        case .visual: contentHeight
        case .fisheye, .ship: fontSize * 8.5
        // Odak: büyük odak kelimesi + yukarıda küçülen üç kelime (FocusStack.anchor ile).
        case .focus: fontSize * 7.5
        // Kolaj: şeritli odak kelimesi + yukarıda iki kelime (CollageStack.anchor ile).
        case .collage: fontSize * 6.5
        // Takımyıldız: zikzak ve alt sıralar için alan.
        case .constellation: fontSize * 7
        }
    }
}

/// Visual stil (M5-T9, docs/ui_ux_brief.md §7.2): ortalı düz satırlar. Odaktaki satırda geçmiş kelimeler söz,
/// aktif kelime vurgu, gelecek kelimeler ikincil renkte; altında sonraki satır ikincil renkte ve küçük.
///
/// Kelime dolgusu soldan sağa ilerlemeyle: `exact` keskin kenar, `estimated` yumuşak kenar (karaoke dolgusu). Satır
/// geçişi yay animasyonu (Hareketi Azalt'ta yalnız opaklık). Görünüm saf: aynı `frame` aynı görüntüyü verir.
///
/// Kelime simgeleri (ui_ux_brief §7.2): eşleşen kelimenin hemen yanında. Yeri satır boyunca ayrılmıştır (simge
/// çıkınca kelimeler kaymaz); kelime söylenmeden önce ikincil renkte soluk (yoksa satır ortasında boşluk kalır),
/// söylenince vurgu renginde 1,2× pop, satır bitince söz renginde %40.
public struct VisualLyricsView: View, Equatable {
    nonisolated public static func == (a: VisualLyricsView, b: VisualLyricsView) -> Bool { a.renderKey == b.renderKey }

    let lines: [LyricLine]
    let frame: LyricsFrame
    let isInstrumental: Bool
    let icons: LyricsIconSet?
    let colors: LyricsColors
    let appearance: LyricsAppearance

    public init(lines: [LyricLine], frame: LyricsFrame, isInstrumental: Bool = false, icons: LyricsIconSet? = nil,
                colors: LyricsColors = .fallback, appearance: LyricsAppearance = LyricsAppearance()) {
        self.lines = lines
        self.frame = frame
        self.isInstrumental = isInstrumental
        self.icons = icons
        self.colors = colors
        self.appearance = appearance
    }

    private var focus: Int? { frame.focusLineIndex().flatMap { lines.indices.contains($0) ? $0 : nil } }

    /// Görüntüyü belirleyen değerler (M8-T1 boş kare atlama): `.equatable()` ile kullanılınca değişmeyen karelerde gövde
    /// yeniden hesaplanmaz. Kelimeler arası boşlukta sabit; dolgu, simge pop'u ve enstrümantal noktalar sürerken değişir.
    struct RenderKey: Equatable {
        var lineCount: Int
        var firstStart: TimeInterval
        var focus: Int?
        var line: Int?
        var word: Int?
        var progress: Int
        var focusEnded: Bool
        var nextEnded: Bool
        var pop: Int
        var dots: TimeInterval?
        var iconsTrack: String?
        var iconLines: Int
        var colors: [Double]
        var appearance: LyricsAppearance
    }

    nonisolated var renderKey: RenderKey {
        let f = frame.focusLineIndex().flatMap { lines.indices.contains($0) ? $0 : nil }
        var pop = 0
        if let l = frame.lineIndex, let w = frame.wordIndex, lines.indices.contains(l), lines[l].words.indices.contains(w) {
            pop = Int((min(frame.time - lines[l].words[w].start, 1) * 100).rounded())
        }
        let c = [colors.lyric, colors.highlight, colors.secondary].flatMap { [$0.x, $0.y, $0.z] }
        return RenderKey(
            lineCount: lines.count, firstStart: lines.first?.start ?? 0, focus: f, line: frame.lineIndex, word: frame.wordIndex,
            progress: Int((frame.wordProgress * 200).rounded()),
            focusEnded: f.map { frame.time >= lines[$0].end } ?? false,
            nextEnded: f.flatMap { lines.indices.contains($0 + 1) ? frame.time >= lines[$0 + 1].end : nil } ?? false,
            pop: pop, dots: isInstrumental || frame.isInstrumentalBreak ? frame.time : nil,
            iconsTrack: icons?.trackID, iconLines: icons?.lines.count ?? 0, colors: c, appearance: appearance)
    }

    public var body: some View {
        ZStack {
            Scrim(opacity: appearance.scrimOpacity)
            if isInstrumental || frame.isInstrumentalBreak {
                InstrumentalDots(time: frame.time, color: LyricsColors.color(colors.secondary), size: appearance.fontSize,
                                 reduceMotion: appearance.reduceMotion)
                    .transition(.opacity)
            } else if let focus {
                VStack(spacing: appearance.fontSize * 0.35) {
                    FocusLine(line: lines[focus], frame: frame, isActive: frame.lineIndex == focus, colors: colors,
                              appearance: appearance, lineIndex: focus, icons: icons?.icons(forLine: focus) ?? [])
                    if focus + 1 < lines.count {
                        Text(lines[focus + 1].text)
                            .font(appearance.font(appearance.fontSize * LyricsAppearance.nextLineScale))
                            .foregroundStyle(LyricsColors.color(colors.secondary))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(maxWidth: appearance.maxWidth)
                    }
                }
                .id(focus)
                .transition(Self.lineTransition(appearance))
            }
        }
        .animation(appearance.reduceMotion ? .easeInOut(duration: 0.24) : .spring(response: 0.45, dampingFraction: 0.85),
                   value: focus)
        .animation(.easeInOut(duration: 0.35), value: frame.isInstrumentalBreak)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lyrics.visual")
    }

    /// Satır geçişi: eski grup (odak + sonraki satır) hızla söner, yeni grup ondan sonra alttan gelir. İkisi aynı anda
    /// görünmez; yoksa geçiş boyunca eski ve yeni satırlar üst üste biner (M5-T9 elle test bulgusu, hızlı satırlarda
    /// sürekli). Hareketi Azalt'ta yalnız opaklık.
    static let removalDuration = 0.12

    static func lineTransition(_ appearance: LyricsAppearance) -> AnyTransition {
        let removal = AnyTransition.opacity.animation(.easeIn(duration: removalDuration))
        if appearance.reduceMotion {
            return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(removalDuration)), removal: removal)
        }
        return .asymmetric(
            insertion: AnyTransition.offset(y: appearance.fontSize * 0.6).combined(with: .opacity)
                .animation(.spring(response: 0.4, dampingFraction: 0.9).delay(removalDuration)),
            removal: AnyTransition.offset(y: -appearance.fontSize * 0.4).combined(with: .opacity)
                .animation(.easeIn(duration: removalDuration)))
    }

    /// SF Pro Rounded, yarı kalın (varsayılan sahne, docs/backend_schema.md §4).
    static func font(_ size: CGFloat) -> Font { LyricsAppearance().font(size) }
}

/// Odaktaki satır: kelimeler ayrı, ortalanmış ve dengeli satırlara bölünmüş.
struct FocusLine: View {
    let line: LyricLine
    let frame: LyricsFrame
    /// Satır şu an söyleniyor mu (boşlukta odaktaki satır geçmiş ya da gelecek olabilir).
    let isActive: Bool
    let colors: LyricsColors
    let appearance: LyricsAppearance
    var lineIndex = 0
    /// Bu satırın simgeleri (kelime indeksine bağlı).
    var icons: [LineIcon] = []

    var body: some View {
        if line.words.isEmpty {
            Text(line.text)
                .font(appearance.font(appearance.fontSize))
                .foregroundStyle(LyricsColors.color(isActive || frame.time >= line.end ? colors.lyric : colors.secondary))
                .multilineTextAlignment(.center)
                .frame(maxWidth: appearance.maxWidth)
        } else {
            words
        }
    }

    var words: some View {
        BalancedFlowLayout(spacing: appearance.fontSize * 0.28, lineSpacing: appearance.fontSize * LyricsAppearance.lineSpacing) {
            ForEach(Array(line.words.enumerated()), id: \.offset) { index, word in
                let wordView = WordView(text: word.text, state: state(index), soft: word.quality == .estimated, colors: colors,
                                        size: appearance.fontSize, appearance: appearance)
                if let icon = icons.first(where: { $0.wordIndex == index }) {
                    // Kelime ve simgesi tek parça: sıra sonunda birlikte kayar.
                    HStack(spacing: appearance.fontSize * 0.18) {
                        wordView
                        WordIconView(icon: icon, pop: IconPop.state(icon, line: line, lineIndex: lineIndex, frame: frame, inFocus: true,
                                                                     reduceMotion: appearance.reduceMotion),
                                     isActiveLine: isActive, colors: colors, size: appearance.fontSize)
                    }
                } else {
                    wordView
                }
            }
        }
        .frame(maxWidth: appearance.maxWidth)
    }

    func state(_ index: Int) -> WordView.State {
        // Boşlukta odaktaki satır ya bitmiştir (tamamı söylenmiş) ya da başlamamıştır.
        guard isActive else { return frame.time >= line.end ? .past : .future }
        guard let active = frame.wordIndex else { return .future }
        if index < active { return .past }
        if index == active { return .active(frame.wordProgress) }
        return .future
    }
}

struct WordView: View {
    enum State: Equatable {
        case past
        case active(Double)
        case future
    }

    let text: String
    let state: State
    let soft: Bool
    let colors: LyricsColors
    let size: CGFloat
    var appearance = LyricsAppearance()

    var body: some View {
        let base = Text(text).font(appearance.font(size))
        switch state {
        case .past:
            base.foregroundStyle(LyricsColors.color(colors.lyric))
        case .future:
            base.foregroundStyle(LyricsColors.color(colors.secondary))
        case let .active(progress):
            base.foregroundStyle(LyricsColors.color(colors.secondary))
                .overlay {
                    base.foregroundStyle(LyricsColors.color(colors.highlight))
                        .mask { FillMask(progress: progress, feather: soft ? 0.35 : 0.02) }
                }
        }
    }
}

/// Kelimenin yanındaki simge. Kutusu her zaman yer kaplar; durum yalnız renk, opaklık ve ölçekle değişir.
struct WordIconView: View {
    let icon: LineIcon
    let pop: (scale: Double, opacity: Double)
    let isActiveLine: Bool
    let colors: LyricsColors
    let size: CGFloat

    /// Simge kutusu punto değerine oranla (pop 1,2× ile yazı yüksekliğine yaklaşır).
    static let side: CGFloat = 0.72
    /// Kelimesi henüz söylenmemiş simge: ikincil renkte, küçük ve soluk.
    static let pendingScale = 0.85
    static let pendingOpacity = 0.35

    /// (renk, ölçek, opaklık).
    var look: (color: SIMD3<Double>, scale: Double, opacity: Double) {
        if pop.opacity == 0 { return (colors.secondary, Self.pendingScale, Self.pendingOpacity) }
        return (isActiveLine ? colors.highlight : colors.lyric, pop.scale, pop.opacity)
    }

    var body: some View {
        let side = size * Self.side
        let look = look
        Group {
            if let symbol = icon.symbol {
                Image(systemName: symbol)
                    .font(.system(size: side * 0.82, weight: .semibold))
                    .foregroundStyle(LyricsColors.color(look.color))
            } else {
                Text(icon.emoji).font(.system(size: side * 0.8))
            }
        }
        .frame(width: side, height: side)
        .scaleEffect(look.scale)
        .opacity(look.opacity)
        .accessibilityHidden(true)
    }
}

/// Soldan sağa dolgu maskesi; `feather` yumuşak kenarın kelime genişliğine oranı.
struct FillMask: View {
    let progress: Double
    let feather: Double

    var body: some View {
        // Kenar, ilerleme 0'da tamamen solda, 1'de tamamen sağda olacak şekilde ölçeklenir.
        let edge = progress * (1 + feather)
        LinearGradient(stops: [
            .init(color: .black, location: max(0, edge - feather)),
            .init(color: .clear, location: min(1, max(edge, 0.0001))),
        ], startPoint: .leading, endPoint: .trailing)
    }
}

/// Metnin arkasında koyu, kenarları yumuşak zemin: pencereyi dolduran eliptik gradyan, kenarda tamamen saydam
/// (ucuz: bulanıklık yok; ui_ux_brief §9 "scrim").
struct Scrim: View {
    let opacity: Double
    var body: some View {
        Rectangle()
            .fill(EllipticalGradient(
                stops: [.init(color: .black.opacity(opacity), location: 0),
                        .init(color: .black.opacity(opacity * 0.6), location: 0.55),
                        .init(color: .clear, location: 1)],
                center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5))
            .allowsHitTesting(false)
    }
}

/// Metal stillerde enstrümantal ara: Metal katmanı sönükken zemin ve üç nokta.
struct InstrumentalBreakView: View {
    let time: TimeInterval
    let colors: LyricsColors
    let appearance: LyricsAppearance

    var body: some View {
        ZStack {
            Scrim(opacity: appearance.scrimOpacity)
            InstrumentalDots(time: time, color: LyricsColors.color(colors.secondary), size: appearance.fontSize,
                             reduceMotion: appearance.reduceMotion)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("lyrics.instrumentalBreak")
    }
}

/// Enstrümantal: üç nokta, her biri 1,2 sn döngüde sırayla parlar.
struct InstrumentalDots: View {
    let time: TimeInterval
    let color: Color
    let size: CGFloat
    /// Hareketi Azalt: noktalar sabit (nabız yok; docs/ui_ux_brief.md §8).
    var reduceMotion = false

    var body: some View {
        let phase = (time.truncatingRemainder(dividingBy: 1.2) + 1.2).truncatingRemainder(dividingBy: 1.2) / 1.2
        HStack(spacing: size * 0.35) {
            ForEach(0..<3, id: \.self) { i in
                let distance = abs(phase * 3 - (Double(i) + 0.5))
                Circle()
                    .fill(color)
                    .frame(width: size * 0.28, height: size * 0.28)
                    .opacity(reduceMotion ? 0.7 : 0.3 + 0.7 * max(0, 1 - distance))
            }
        }
    }
}

/// Satırları ortalayan akış düzeni; satırlar dengeli bölünür (ui_ux_brief §7.2): açgözlü yerleşimin satır sayısı
/// korunarak en dar genişlik aranır, böylece son satır tek kelimede kalmaz.
struct BalancedFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = Self.rows(sizes.map(\.width), maxWidth: proposal.width ?? .infinity, spacing: spacing)
        let width = rows.map { row in rowWidth(row, sizes) }.max() ?? 0
        let height = rows.map { row in row.map { sizes[$0].height }.max() ?? 0 }.reduce(0, +)
            + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = Self.rows(sizes.map(\.width), maxWidth: bounds.width, spacing: spacing)
        var y = bounds.minY
        for row in rows {
            let height = row.map { sizes[$0].height }.max() ?? 0
            var x = bounds.midX - rowWidth(row, sizes) / 2
            for index in row {
                subviews[index].place(at: CGPoint(x: x, y: y + (height - sizes[index].height) / 2), proposal: .unspecified)
                x += sizes[index].width + spacing
            }
            y += height + lineSpacing
        }
    }

    private func rowWidth(_ row: [Int], _ sizes: [CGSize]) -> CGFloat {
        row.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(row.count - 1, 0))
    }

    /// Bölmede genişlik toleransı. Ölçümde bildirilen genişlik (en geniş sıra) yerleşimde piksele yuvarlanmış ve farklı
    /// toplama sırasıyla geri gelir; tolerans olmadan sınırdaki kelime yeni sıraya düşer, fazladan sıra ayrılan
    /// yüksekliğin dışına (sonraki satırın üstüne) taşar.
    static let tolerance: CGFloat = 1

    /// Satırlara bölme: önce `maxWidth` ile açgözlü, sonra aynı satır sayısını veren en dar genişlik (ikili arama).
    static func rows(_ widths: [CGFloat], maxWidth: CGFloat, spacing: CGFloat) -> [[Int]] {
        func greedy(_ limit: CGFloat) -> [[Int]] {
            var rows: [[Int]] = []
            var current: [Int] = []
            var width: CGFloat = 0
            for (i, w) in widths.enumerated() {
                let next = current.isEmpty ? w : width + spacing + w
                if !current.isEmpty, next > limit + tolerance {
                    rows.append(current)
                    current = [i]
                    width = w
                } else {
                    current.append(i)
                    width = next
                }
            }
            if !current.isEmpty { rows.append(current) }
            return rows
        }
        let base = greedy(maxWidth)
        guard base.count > 1 else { return base }
        var low = widths.max() ?? 0, high = min(maxWidth, widths.reduce(0, +) + spacing * CGFloat(widths.count))
        for _ in 0..<12 {
            let mid = (low + high) / 2
            if greedy(mid).count <= base.count { high = mid } else { low = mid }
        }
        return greedy(high)
    }
}
