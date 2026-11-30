// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import SceneEngine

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

    public init(
        thickness: Double = 12, glow: Double = 55, intensity: Double = 0.8, flowPeriod: Double = 12,
        stops: Double = 2, ratio: Double = 0.6,
        primary: SIMD3<Float> = SIMD3(1, 0.15, 0.35), secondary: SIMD3<Float> = SIMD3(0.15, 0.25, 1)
    ) {
        self.thickness = thickness
        self.glow = glow
        self.intensity = intensity
        self.flowPeriod = flowPeriod
        self.stops = stops
        self.ratio = ratio
        self.primary = primary
        self.secondary = secondary
    }

    /// Kalınlığın dışındaki üstel düşüşün uzunluğu (pt).
    public var falloff: Double { glow * 0.6 + 4 }

    /// Işığın içeri doğru uzandığı toplam mesafe: yoğunluğun %1'e indiği yer (pt).
    public var reach: Double { thickness + log(100) * falloff }

    /// Nabız parıltıyı en çok `RimDynamics.maxGlowScale` katına çıkardığında ulaşılan mesafe; şerit bununla
    /// boyutlanır, ışık şerit sınırında kesilmez.
    public var peakReach: Double { thickness + log(100) * falloff * RimDynamics.maxGlowScale }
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
    public let strips: [RimStrip]

    /// - Parameter maxBandFraction: Şerit kalınlığının ekranın kısa kenarına oranı üst sınırı.
    public init(screenSize: CGSize, cornerRadius: Double, params: RimParams, maxBandFraction: Double = 0.25) {
        self.screenSize = screenSize
        self.cornerRadius = cornerRadius
        let w = screenSize.width, h = screenSize.height
        let band = min(params.peakReach, Double(min(w, h)) * maxBandFraction).rounded(.up)
        self.band = band
        let b = CGFloat(band)
        strips = [
            RimStrip(edge: .top, rect: CGRect(x: 0, y: 0, width: w, height: b)),
            RimStrip(edge: .bottom, rect: CGRect(x: 0, y: h - b, width: w, height: b)),
            RimStrip(edge: .left, rect: CGRect(x: 0, y: b, width: b, height: max(0, h - 2 * b))),
            RimStrip(edge: .right, rect: CGRect(x: w - b, y: b, width: b, height: max(0, h - 2 * b))),
        ].filter { $0.rect.width > 0 && $0.rect.height > 0 }
    }

    /// Şeritlerin kapladığı alanın ekrana oranı.
    public var coverage: Double {
        strips.reduce(0) { $0 + Double($1.rect.width * $1.rect.height) } / Double(screenSize.width * screenSize.height)
    }
}
