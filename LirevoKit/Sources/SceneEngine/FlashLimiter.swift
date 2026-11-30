// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Yanıp sönme güvenliği (M4-T5; docs/prd.md R6, docs/ui_ux_brief.md §10, WCAG 2.3.1): ışığın parlaklığında
/// herhangi bir 1 sn içinde en fazla 3 flaşa izin verir. WCAG'daki gibi bir flaş iki zıt büyük değişimdir
/// (yükseliş + sönüş); sınır saniyede `maxChanges` = 6 değişim olarak uygulanır.
///
/// Parlaklık, ışığın göreli toplam miktarıdır (`yoğunluk çarpanı × parıltı çarpanı`, durağanken 1).
/// - **Büyük değişim:** son dönüm noktasından `threshold`'dan fazla sapma. Dönüm noktası, aynı yönde ilerleyen
///   sinyalle birlikte uç değere kayar. Böylece bir nabzın yükselişi ve sönüşü ayrı değişimler sayılır.
/// - **Sınıra gelindiğinde:** ters yöndeki hareket eşiğin hemen altında tutulur ve sinyal düşük geçiren filtreyle
///   yumuşar. Aynı yönde ilerleme yeni bir değişim sayılmaz, serbesttir. Pencere boşalınca çıktı girdiyi yeniden izler.
public struct FlashLimiter: Sendable {
    /// Normal eşik: göreli parlaklıkta %20.
    public static let threshold = 0.2
    /// Işık renklerinden biri doygun kırmızıysa (WCAG kırmızı flaş) eşik.
    public static let redThreshold = 0.1
    /// WCAG 2.3.1: herhangi bir 1 sn'de en fazla 3 flaş.
    public static let maxFlashes = 3
    /// Bir flaş iki zıt değişim olduğundan pencere başına değişim sınırı.
    public static let maxChanges = maxFlashes * 2
    public static let window = 1.0
    /// Sınırdayken uygulanan düşük geçiren filtrenin zaman sabiti (sn).
    public static let smoothingTau = 0.25

    /// Doygun kırmızı renkte daha sıkı eşik uygulanır.
    public var saturatedRed = false

    private var output: Double?
    private var anchor = 1.0
    /// +1 yükseliş, -1 düşüş, 0 henüz değişim yok.
    private var direction = 0
    private var changes: [Double] = []

    public init() {}

    public var currentThreshold: Double { saturatedRed ? Self.redThreshold : Self.threshold }

    /// `time` anındaki girdi parlaklığını sınırlanmış parlaklığa çevirir. `dt`: önceki çağrıdan bu yana geçen süre.
    public mutating func limit(_ input: Double, at time: Double, dt: Double) -> Double {
        let threshold = currentThreshold
        changes.removeAll { $0 <= time - Self.window }
        guard let previous = output else {
            output = input
            anchor = input
            return input
        }
        var y = input
        if changes.count >= Self.maxChanges {
            // Sınırda: yumuşat ve dönüm noktasından ters yöne eşiği aşmasına izin verme.
            let alpha = dt > 0 ? 1 - exp(-dt / Self.smoothingTau) : 0
            y = previous + (input - previous) * alpha
            let margin = threshold * 0.999
            switch direction {
            case 1: y = max(y, anchor - margin)
            case -1: y = min(y, anchor + margin)
            default: y = min(max(y, anchor - margin), anchor + margin)
            }
        }
        // Dönüm noktası takibi ve değişim sayımı (çıktı üzerinde).
        if (direction == 1 && y > anchor) || (direction == -1 && y < anchor) {
            anchor = y
        } else if abs(y - anchor) > threshold {
            changes.append(time)
            direction = y > anchor ? 1 : -1
            anchor = y
        }
        output = y
        return y
    }

    /// Son `window` içindeki büyük değişim sayısı (teşhis, testler).
    public func recentChanges(at time: Double) -> Int {
        changes.filter { $0 > time - Self.window }.count
    }

    /// Bir rengin WCAG anlamında doygun kırmızı olup olmadığı: doğrusal sRGB'de R / (R+G+B) ≥ 0,8.
    public static func isSaturatedRed(_ linear: SIMD3<Float>) -> Bool {
        let sum = linear.x + linear.y + linear.z
        return sum > 0.01 && linear.x / sum >= 0.8
    }
}
