// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// Notch'lu ekranlarda ışığın davranışı (docs/ui_ux_brief.md §7.1, backend_schema §4 `rim.notch`).
public enum NotchMode: String, Sendable, Equatable, Codable {
    /// Işık notch'un alt kenarını ve yanlarını `NotchGeometry.gap` boşlukla takip eder (varsayılan).
    case wrap
    /// Üst kenarın ışığı notch'un yatay aralığında kesilir.
    case skip
}

/// Notch dikdörtgeni (ekran koordinatları, pt, sol üst başlangıç, y aşağı).
public enum NotchGeometry {
    /// "Sar" modunda notch ile ışık arasındaki boşluk (pt).
    public static let gap = 3.0
    /// Notch'un alt köşe yarıçapı (yaklaşık, pt).
    public static let cornerRadius = 8.0

    /// `safeAreaInsets.top` ve menü çubuğunun kullanılabilir sol/sağ alanlarından (`auxiliaryTopLeftArea`,
    /// `auxiliaryTopRightArea`; ekrana göre, AppKit koordinatları) notch. Notch yoksa `nil`.
    public static func rect(screenSize: CGSize, safeAreaTop: CGFloat, leftArea: CGRect?, rightArea: CGRect?) -> CGRect? {
        guard safeAreaTop > 0, let left = leftArea, let right = rightArea, right.minX > left.maxX else { return nil }
        return CGRect(x: left.maxX, y: 0, width: right.minX - left.maxX, height: safeAreaTop)
    }
}

/// Çerçeve ışığının parametreleri (docs/backend_schema.md §4 `rim`, docs/ui_ux_brief.md §7.1).
public struct RimParams: Sendable, Equatable {
    /// Tam yoğunluklu bandın kalınlığı (pt).
    public var thickness: Double
    /// Parıltı 0…100; düşüş uzunluğu `glow × 0.6 + 4` pt.
    public var glow: Double
    /// 0…1.
    public var intensity: Double
    /// Gradient akışının bir turu (sn, saat yönünde).
    public var flowPeriod: Double
    public var stops: Double
    /// 0…1; büyüdükçe birinci renk baskınlaşır.
    public var ratio: Double
    /// Doğrusal sRGB renkler.
    public var primary: SIMD3<Float>
    public var secondary: SIMD3<Float>
    public var notch: NotchMode

    public init(
        thickness: Double = 12, glow: Double = 55, intensity: Double = 0.8, flowPeriod: Double = 12,
        stops: Double = 2, ratio: Double = 0.6,
        primary: SIMD3<Float> = SIMD3(1, 0.15, 0.35), secondary: SIMD3<Float> = SIMD3(0.15, 0.25, 1),
        notch: NotchMode = .wrap
    ) {
        self.thickness = thickness
        self.glow = glow
        self.intensity = intensity
        self.flowPeriod = flowPeriod
        self.stops = stops
        self.ratio = ratio
        self.primary = primary
        self.secondary = secondary
        self.notch = notch
    }

    /// Kalınlığın dışındaki üstel düşüşün uzunluğu (pt).
    public var falloff: Double { glow * 0.6 + 4 }

    /// Işığın içeri doğru uzandığı toplam mesafe: yoğunluğun %1'e indiği yer (pt).
    public var reach: Double { thickness + log(100) * falloff }
}

/// Bir şerit pencerenin konumu.
public struct RimStrip: Sendable, Equatable {
    public enum Edge: String, Sendable, CaseIterable { case top, bottom, left, right }
    public let edge: Edge
    /// Ekran koordinatlarında (pt, sol üst köşe başlangıç, y aşağı).
    public let rect: CGRect
}

/// Işık katmanının geometrisi: tam ekran pencere yerine kenar başına ince şeritler (docs/trd.md §4.7, M4-T1 bulgusu).
/// Üst ve alt şerit tam genişlikte; sol ve sağ şerit aralarında, üst üste binmeden.
public struct RimGeometry: Sendable, Equatable {
    public let screenSize: CGSize
    public let cornerRadius: Double
    public let band: Double
    /// Notch (y aşağı ekran koordinatları); yoksa `nil`.
    public let notch: CGRect?
    public let notchMode: NotchMode
    /// Üst şeridin yüksekliği: "sar" modunda ışık notch'un altına da uzandığı için notch kadar uzar.
    public let topBand: Double
    public let strips: [RimStrip]

    /// - Parameter maxBandFraction: Şerit kalınlığının ekranın kısa kenarına oranı üst sınırı.
    public init(screenSize: CGSize, cornerRadius: Double, params: RimParams, notch: CGRect? = nil, maxBandFraction: Double = 0.25) {
        self.screenSize = screenSize
        self.cornerRadius = cornerRadius
        self.notch = notch
        notchMode = params.notch
        let w = screenSize.width, h = screenSize.height
        let band = min(params.reach, Double(min(w, h)) * maxBandFraction).rounded(.up)
        self.band = band
        let top = (notch != nil && params.notch == .wrap) ? (band + Double(notch!.maxY) + NotchGeometry.gap).rounded(.up) : band
        topBand = top
        let b = CGFloat(band), t = CGFloat(top)
        strips = [
            RimStrip(edge: .top, rect: CGRect(x: 0, y: 0, width: w, height: t)),
            RimStrip(edge: .bottom, rect: CGRect(x: 0, y: h - b, width: w, height: b)),
            RimStrip(edge: .left, rect: CGRect(x: 0, y: t, width: b, height: max(0, h - t - b))),
            RimStrip(edge: .right, rect: CGRect(x: w - b, y: t, width: b, height: max(0, h - t - b))),
        ].filter { $0.rect.width > 0 && $0.rect.height > 0 }
    }

    /// Şeritlerin kapladığı alanın ekrana oranı.
    public var coverage: Double {
        strips.reduce(0) { $0 + Double($1.rect.width * $1.rect.height) } / Double(screenSize.width * screenSize.height)
    }
}
