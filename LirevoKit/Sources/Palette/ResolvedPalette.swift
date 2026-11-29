// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// Sahnenin kullandığı beş renk rolü (docs/backend_schema.md §5, §5.1).
public struct ResolvedPalette: Sendable, Equatable, Codable {
    public var lyric: OKLab
    public var highlight: OKLab
    public var secondary: OKLab
    public var rimPrimary: OKLab
    public var rimSecondary: OKLab

    public init(lyric: OKLab, highlight: OKLab, secondary: OKLab, rimPrimary: OKLab, rimSecondary: OKLab) {
        self.lyric = lyric
        self.highlight = highlight
        self.secondary = secondary
        self.rimPrimary = rimPrimary
        self.rimSecondary = rimSecondary
    }

    /// Kapak yokken ve ilk açılışta kullanılan varsayılan (sahnenin elle renk varsayılanlarıyla aynı,
    /// docs/backend_schema.md §4).
    public static let fallback = ResolvedPalette(
        lyric: OKLab(hex: "#F5F5F7")!, highlight: OKLab(hex: "#FF6B9A")!, secondary: OKLab(hex: "#8E8E93")!,
        rimPrimary: OKLab(hex: "#FF6B9A")!, rimSecondary: OKLab(hex: "#6B8BFF")!)

    /// İki palet arasında geçiş (parça değişiminde 800 ms, docs/trd.md §4.3).
    public func mixed(with other: ResolvedPalette, _ t: Double) -> ResolvedPalette {
        ResolvedPalette(
            lyric: lyric.mixed(with: other.lyric, t), highlight: highlight.mixed(with: other.highlight, t),
            secondary: secondary.mixed(with: other.secondary, t), rimPrimary: rimPrimary.mixed(with: other.rimPrimary, t),
            rimSecondary: rimSecondary.mixed(with: other.rimSecondary, t))
    }
}

/// Palet hazır (docs/backend_schema.md §6). Tüketici: SceneEngine, menü paneli.
public struct PaletteReady: BusEvent, Equatable {
    /// Paletin ait olduğu parça kimliği (`Track.id`); varsayılan palete dönüşte `nil`.
    public let trackID: String?
    public let palette: ResolvedPalette
    public let extracted: ExtractedPalette?

    public init(trackID: String?, palette: ResolvedPalette, extracted: ExtractedPalette?) {
        self.trackID = trackID
        self.palette = palette
        self.extracted = extracted
    }
}

/// Çıkarılan 3 rolü sahnenin 5 rolüne eşler, ardından kontrast koruyucuyu uygular (docs/backend_schema.md §5.1,
/// docs/ui_ux_brief.md §9).
public enum PaletteMapper {
    /// Monokrom kapaklarda vurgu: sahnenin nötr aksanı (sıcak beyaz).
    public static let neutralAccent = OKLab(L: 0.93, a: 0.004, b: 0.025)
    /// Işık rollerinin en düşük açıklığı: ekran kenarı ışığında koyu renk ışık vermez (kullanıcı kararı, 2026-11-30).
    public static let minimumRimLightness = 0.55

    public static func resolve(_ extracted: ExtractedPalette, saturationBoost: Double = 0) -> ResolvedPalette {
        let p = extracted.primary
        // lyric: primary tonu, L ≈ 0,95, kroma ≤ 0,03 (neredeyse beyaz).
        let lyric = p.with(L: 0.95, chroma: min(p.chroma, 0.03)).clampedToSRGB()
        let accent = extracted.isMonochrome ? neutralAccent : extracted.highlight
        let boost = 1 + max(-1, min(saturationBoost, 1))
        func boosted(_ c: OKLab) -> OKLab { c.with(chroma: c.chroma * boost).clampedToSRGB() }
        /// Işık rolü: doygunluk ayarı + alt açıklık sınırı (ton korunur).
        func rim(_ c: OKLab) -> OKLab {
            let b = boosted(c)
            return b.L >= minimumRimLightness ? b : b.with(L: minimumRimLightness).clampedToSRGB()
        }
        let mapped = ResolvedPalette(
            lyric: lyric,
            highlight: boosted(accent),
            secondary: extracted.secondary,
            rimPrimary: rim(p),
            rimSecondary: rim(accent))
        return ContrastGuard.apply(mapped)
    }
}

/// Metin rollerinin koyu sahne zemininde okunabilirliğini garanti eder (docs/ui_ux_brief.md §9).
///
/// Referans: metnin arkasındaki zeminin bağıl parlaklığı **en fazla `backgroundLuminance`** olur (sahne zemini
/// ve masaüstü scrim'i bu sınırı korumakla yükümlüdür). Kontrast bu en kötü duruma göre hesaplanır; yetmiyorsa
/// renk tonu korunarak OKLab L yükseltilir (gerekirse kroma gamuta sığacak kadar azalır). Işık rolleri metin
/// değildir, dokunulmaz.
public enum ContrastGuard {
    public static let backgroundLuminance = 0.05
    public static let textMinimum = 4.5
    public static let secondaryMinimum = 3.0

    /// Zemine göre kontrast (WCAG).
    public static func contrast(of color: OKLab) -> Double {
        (color.relativeLuminance + 0.05) / (backgroundLuminance + 0.05)
    }

    public static func apply(_ palette: ResolvedPalette) -> ResolvedPalette {
        var result = palette
        result.lyric = ensure(palette.lyric, minimum: textMinimum)
        result.highlight = ensure(palette.highlight, minimum: textMinimum)
        result.secondary = ensure(palette.secondary, minimum: secondaryMinimum)
        return result
    }

    static func ensure(_ color: OKLab, minimum: Double) -> OKLab {
        let start = color.clampedToSRGB()
        guard contrast(of: start) < minimum else { return start }
        var lo = start.L, hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if contrast(of: start.with(L: mid).clampedToSRGB()) >= minimum { hi = mid } else { lo = mid }
        }
        return start.with(L: hi).clampedToSRGB()
    }
}
