// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Telifsiz sentetik sözler (ui_ux_brief.md §2 demo zaman çizgisi tarzında).
enum SyntheticLyrics {
    static let lines: [String] = [
        "Işık yavaşça yükselir",
        "Şehrin üstünde sessiz bir dalga",
        "Gece uzun, adımlar hafif",
        "Bir renk kalır avucunda",
        "Pencereden süzülen ritim",
        "Yeniden başlar her nefes",
        "Kenarlarda parlayan anlar",
        "Kalbin sesi biraz daha yakın",
        "Uzak bir şarkı, tanıdık bir yol",
        "Yıldızlar sayar zamanı",
        "Sabaha kadar dönen düşler",
        "Sesini bırak, dalga gelsin",
        "Light is rising slowly now",
        "Every color finds a name",
        "Hold the moment, let it glow",
        "Turning softly into gold",
        "Bir daha, bir daha, yükselir",
        "Işık yavaşça söner",
        "Ve yine başlar en baştan",
        "Sessizlikte bir melodi",
        "Gölgeler bile dans eder",
        "Kıyıda bekleyen bir ışık",
        "Son satır, ilk nefes",
        "Işık yavaşça yükselir",
    ]
}

/// Sahne sabitleri: ui_ux_brief.md §7.2 (Fisheye, lens gücü 0.35; Sahne Modu yazı boyu ekran yüksekliğinin %7'si,
/// satır aralığı 1.15, satır genişliği ekranın %70'i; satır geçişi spring 0.45 / 0.85).
struct SceneSpec {
    static let lineDuration: Double = 1.6
    static let lensPower: Double = 0.35
    static let fontFraction: Double = 0.07
    static let lineSpacing: Double = 1.15
    static let widthFraction: Double = 0.70
    static let lensRadiusFraction: Double = 0.40   // görünüm yüksekliğine oran
    static let springResponse: Double = 0.45
    static let springDamping: Double = 0.85

    static let background = NSColor(srgbRed: 0.05, green: 0.05, blue: 0.08, alpha: 1)
    static let lyric = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1)
    static let highlight = NSColor(srgbRed: 1.0, green: 0.62, blue: 0.25, alpha: 1)
    static let secondary = NSColor(srgbRed: 0.70, green: 0.72, blue: 0.80, alpha: 1)

    /// t anındaki aktif satır ve satır içi ilerleme (0..1).
    static func position(at t: Double, lineCount: Int) -> (line: Int, progress: Double) {
        let index = Int(t / lineDuration)
        return (index % lineCount, (t - Double(index) * lineDuration) / lineDuration)
    }
}

/// Sönümlü yay (SwiftUI `.spring(response:dampingFraction:)` ile aynı parametreler).
struct Spring {
    var value: Double
    var velocity: Double = 0
    let stiffness = pow(2 * .pi / SceneSpec.springResponse, 2)
    let damping = 4 * .pi * SceneSpec.springDamping / SceneSpec.springResponse

    mutating func step(toward target: Double, dt: Double) {
        let steps = max(1, Int(dt / 0.002))
        let h = dt / Double(steps)
        for _ in 0..<steps {
            let force = -stiffness * (value - target) - damping * velocity
            velocity += force * h
            value += velocity * h
        }
    }
}
