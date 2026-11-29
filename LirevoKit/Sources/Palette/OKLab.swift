// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// OKLab renk (Björn Ottosson, 2020). `L` 0…1, `a`/`b` yaklaşık −0,4…0,4. Paletin bütün hesapları bu uzayda yapılır
/// (docs/trd.md §4.3); sRGB'ye yalnız çizim ve kontrast için çevrilir.
public struct OKLab: Sendable, Equatable, Hashable, Codable {
    public var L: Double
    public var a: Double
    public var b: Double

    public init(L: Double, a: Double, b: Double) {
        self.L = L
        self.a = a
        self.b = b
    }

    public var chroma: Double { (a * a + b * b).squareRoot() }
    /// Ton açısı (radyan).
    public var hue: Double { atan2(b, a) }

    public init(L: Double, chroma: Double, hue: Double) {
        self.init(L: L, a: chroma * cos(hue), b: chroma * sin(hue))
    }

    public func distance(to other: OKLab) -> Double {
        let dL = L - other.L, da = a - other.a, db = b - other.b
        return (dL * dL + da * da + db * db).squareRoot()
    }

    /// Doğrusal karışım (`t` 0 → self, 1 → other); palet geçişleri (800 ms) bununla yapılır.
    public func mixed(with other: OKLab, _ t: Double) -> OKLab {
        OKLab(L: L + (other.L - L) * t, a: a + (other.a - a) * t, b: b + (other.b - b) * t)
    }

    public func with(L newL: Double? = nil, chroma newChroma: Double? = nil) -> OKLab {
        let c = newChroma ?? chroma
        let h = hue
        return OKLab(L: newL ?? L, a: chroma > 0 ? c * cos(h) : 0, b: chroma > 0 ? c * sin(h) : 0)
    }

    // MARK: Dönüşümler

    public init(linearSRGB rgb: SIMD3<Double>) {
        let l = 0.4122214708 * rgb.x + 0.5363325363 * rgb.y + 0.0514459929 * rgb.z
        let m = 0.2119034982 * rgb.x + 0.6806995451 * rgb.y + 0.1073969566 * rgb.z
        let s = 0.0883024619 * rgb.x + 0.2817188376 * rgb.y + 0.6299787005 * rgb.z
        let l_ = cbrt(l), m_ = cbrt(m), s_ = cbrt(s)
        self.init(
            L: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_)
    }

    /// sRGB (gama kodlu, 0…1).
    public init(sRGB rgb: SIMD3<Double>) {
        self.init(linearSRGB: SIMD3(SRGB.toLinear(rgb.x), SRGB.toLinear(rgb.y), SRGB.toLinear(rgb.z)))
    }

    /// Doğrusal sRGB; gamut dışında 0…1 aralığının dışına çıkabilir.
    public var linearSRGB: SIMD3<Double> {
        let l_ = L + 0.3963377774 * a + 0.2158037573 * b
        let m_ = L - 0.1055613458 * a - 0.0638541728 * b
        let s_ = L - 0.0894841775 * a - 1.2914855480 * b
        let l = l_ * l_ * l_, m = m_ * m_ * m_, s = s_ * s_ * s_
        return SIMD3(
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    /// Gama kodlu sRGB, 0…1'e kırpılmış.
    public var sRGB: SIMD3<Double> {
        let lin = linearSRGB
        return SIMD3(SRGB.fromLinear(lin.x), SRGB.fromLinear(lin.y), SRGB.fromLinear(lin.z))
    }

    public var isInSRGBGamut: Bool {
        let lin = linearSRGB
        let e = 1e-6
        return lin.x >= -e && lin.x <= 1 + e && lin.y >= -e && lin.y <= 1 + e && lin.z >= -e && lin.z <= 1 + e
    }

    /// Tonu ve açıklığı koruyarak kromayı sRGB gamutuna sığana kadar azaltır.
    public func clampedToSRGB() -> OKLab {
        let clampedL = min(max(L, 0), 1)
        var candidate = with(L: clampedL)
        guard !candidate.isInSRGBGamut else { return candidate }
        var lo = 0.0, hi = candidate.chroma
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if candidate.with(chroma: mid).isInSRGBGamut { lo = mid } else { hi = mid }
        }
        candidate = candidate.with(chroma: lo)
        return candidate
    }

    /// WCAG bağıl parlaklığı (gamuta kırpılmış).
    public var relativeLuminance: Double {
        let lin = linearSRGB
        let r = min(max(lin.x, 0), 1), g = min(max(lin.y, 0), 1), b = min(max(lin.z, 0), 1)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// CIELAB (D65) — yalnız ΔE76 karşılaştırması için.
    var cieLab: SIMD3<Double> {
        let lin = linearSRGB
        let r = min(max(lin.x, 0), 1), g = min(max(lin.y, 0), 1), bl = min(max(lin.z, 0), 1)
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * bl) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * bl
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * bl) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389.0 ? cbrt(t) : (24389.0 / 27.0 * t + 16) / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// CIE76 ΔE (CIELAB uzaklığı); docs/trd.md §4.3'teki "ΔE ≥ 25" bu ölçektedir.
    public func deltaE76(to other: OKLab) -> Double {
        let d = cieLab - other.cieLab
        return (d * d).sum().squareRoot()
    }

    /// "L,a,b" (veritabanı biçimi, docs/backend_schema.md §2).
    public var storageString: String { String(format: "%.6f,%.6f,%.6f", L, a, b) }

    public init?(storageString: String) {
        let parts = storageString.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3 else { return nil }
        self.init(L: parts[0], a: parts[1], b: parts[2])
    }

    /// `#RRGGBB` (elle renk modu, docs/backend_schema.md §4).
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(sRGB: SIMD3(Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255))
    }

    public var hex: String {
        let c = sRGB
        return String(format: "#%02X%02X%02X", Int((c.x * 255).rounded()), Int((c.y * 255).rounded()), Int((c.z * 255).rounded()))
    }
}

enum SRGB {
    static func toLinear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func fromLinear(_ v: Double) -> Double {
        let c = min(max(v, 0), 1)
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
}

/// WCAG 2.x kontrast oranı.
public func contrastRatio(_ x: OKLab, _ y: OKLab) -> Double {
    let a = x.relativeLuminance, b = y.relativeLuminance
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
}
