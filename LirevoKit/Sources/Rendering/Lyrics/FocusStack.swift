// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Lyrics

/// Odak stili (M7S-T1, docs/ui_ux_brief.md §7.2): satırın söylenen kelimeleri dikey bir yığın. Son başlayan kelime
/// odakta (büyük, keskin, vurgu renginde); öncekiler her yeni kelimede yukarı itilir, küçülür, solar ve bulanıklaşır.
///
/// - Yığın satır başına: yeni satırın ilk kelimesi başlayınca önceki satırın kelimeleri hızla yukarı çıkıp söner,
///   yeni kelime tek başına odağa gelir.
/// - Saf: aynı zaman aynı yerleşimi verir (geri sarmada aynı görüntü). Her itme bir yay basamağıdır; kelimeler
///   yaydan hızlı gelince basamaklar toplanır, konum sıçramaz.
/// - Hareketi Azalt: yay, vuruş büyümesi ve hareket bulanıklığı yok; yalnız önceki iki kelime görünür, yeni kelime
///   240 ms'de belirir.
enum FocusStack {
    /// Odak kelimesinin yazı boyu, söz boyunun katı.
    static let heroScale: CGFloat = 1.6
    /// Odak noktası (görünüm yüksekliğinin oranı, üstten): yığın yukarıda büyüdüğü için ortanın altında.
    static let anchor: CGFloat = 0.6
    /// Yığının stile göre ayarları (Odak, Kolaj aynı yerleşimi kullanır).
    struct Config: Equatable {
        /// Bu derinlikte kelime tamamen sönmüş olur.
        var maxDepth: Double
        var reduceMotionDepth: Double
        /// Basamak başına solma.
        var fadeStep: Double
        var punchExact: (amount: Double, duration: Double)
        var punchEstimated: (amount: Double, duration: Double)
        var motionBlur: Bool
        /// Yeni kelimenin belirme süresi (exact, estimated).
        var appear: (exact: Double, estimated: Double)

        static func == (a: Config, b: Config) -> Bool {
            a.maxDepth == b.maxDepth && a.reduceMotionDepth == b.reduceMotionDepth && a.fadeStep == b.fadeStep
                && a.punchExact == b.punchExact && a.punchEstimated == b.punchEstimated && a.motionBlur == b.motionBlur
                && a.appear == b.appear
        }

        /// Odak: 3 önceki kelime, güçlü vuruş, hareket bulanıklığı.
        static let focus = Config(maxDepth: 4, reduceMotionDepth: 3, fadeStep: 0.18, punchExact: (0.18, 0.2),
                                  punchEstimated: (0.1, 0.24), motionBlur: true, appear: (0.08, 0.14))
        /// Kolaj (M7S-T2): 2 önceki kelime (yığında en çok 3), "yapıştırma" vuruşu 1,14 → 1, bulanıklık yok. Kâğıt
        /// yarı saydam gelmez: neredeyse anında belirir.
        static let collage = Config(maxDepth: 3, reduceMotionDepth: 3, fadeStep: 0.12, punchExact: (0.14, 0.16),
                                    punchEstimated: (0.08, 0.2), motionBlur: false, appear: (0.02, 0.04))
    }
    static let maxDepth = Config.focus.maxDepth
    /// İtme yayı (kelime geçişleri hızlı; satır kaymasından çevik).
    static let response = 0.22
    static let damping = 0.86
    static let settle = 0.7
    /// Hareket bulanıklığının sürdüğü an (geçişin tepe noktası).
    static let motionBlurExact = 0.12
    static let motionBlurEstimated = 0.2
    /// Önceki satırın yığından çıkışı.
    static let exitDuration = 0.35
    /// Hareketi Azalt'ta belirme.
    static let fadeDuration = 0.24

    struct Item: Equatable {
        var line: Int
        var word: Int
        /// 0: odak; 1, 2, 3: bir, iki, üç önceki kelime (geçişte kesirli).
        var depth: Double
        var opacity: Double
        /// Odak kelimesinin vuruş ölçeği (diğerlerinde 1).
        var punch: Double
        /// 0…1: hareket bulanıklığının gücü (geçişin ilk anı 1).
        var motion: Double
        /// Yatay kayma yönü ve gücü (−1…1): kelimeler eksenin iki yanına dağılır.
        var side: Double
    }

    /// Kritik altı sönümlü yayın 0 → 1 basamak yanıtı.
    static func push(_ elapsed: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        guard elapsed < settle else { return 1 }
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let omegaD = omega * (1 - damping * damping).squareRoot()
        return 1 - exp(-decay * elapsed) * (cos(omegaD * elapsed) + decay / omegaD * sin(omegaD * elapsed))
    }

    static func easeOut(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return 1 - (1 - c) * (1 - c) * (1 - c)
    }

    /// Satırın yığına girdiği an: ilk kelimesinin başlangıcı (kelimesiz satırda satır başı).
    static func start(of line: LyricLine) -> TimeInterval { line.words.first?.start ?? line.start }

    /// Odaktaki satır: başlamış en son satır (sonraki satır başlayana kadar ekranda kalır). Hiç başlamadıysa `nil`.
    static func currentLine(_ lines: [LyricLine], time: TimeInterval) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if start(of: lines[mid]) <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }

    /// Kelimenin yana kayması: eksenin sırayla iki yanı, büyüklüğü kelimeden türetilmiş (0,55…1).
    static func side(line: Int, word: Int) -> Double {
        var hash = UInt64(truncatingIfNeeded: line &* 7919 &+ word &* 104_729) &* 0x9E37_79B9_7F4A_7C15
        hash ^= hash >> 29
        let magnitude = 0.55 + 0.45 * Double(hash % 1000) / 999
        return (word.isMultiple(of: 2) ? -1 : 1) * magnitude
    }

    /// Bu anda çizilecek kelimeler (arkadan öne: derinliği büyük olan önce).
    static func items(lines: [LyricLine], time: TimeInterval, reduceMotion: Bool, config: Config = .focus) -> [Item] {
        guard let current = currentLine(lines, time: time) else { return [] }
        var result = stack(line: current, lines: lines, time: time, reduceMotion: reduceMotion, exit: nil, config: config)
        if current > 0 {
            let elapsed = time - start(of: lines[current])
            let limit = reduceMotion ? fadeDuration : exitDuration
            if elapsed < limit {
                result += stack(line: current - 1, lines: lines, time: time, reduceMotion: reduceMotion, exit: elapsed / limit,
                                config: config)
            }
        }
        return result.sorted { $0.depth > $1.depth }
    }

    /// Bir satırın başlamış kelimeleri. `exit`: satır yığından çıkıyor (0…1).
    private static func stack(line index: Int, lines: [LyricLine], time: TimeInterval, reduceMotion: Bool,
                              exit: Double?, config: Config) -> [Item] {
        let words = lines[index].words
        // Çıkan satır: bütün kelimeleri başlamış sayılır (son hâliyle yukarı çıkar).
        let started = exit == nil ? words.prefix { $0.start <= time }.count : words.count
        guard started > 0 else { return [] }
        let newest = words[started - 1]
        let estimated = newest.quality == .estimated
        let blurWindow = estimated ? motionBlurEstimated : motionBlurExact
        let sinceNewest = time - newest.start
        let motion = reduceMotion || exit != nil || !config.motionBlur ? 0 : max(0, 1 - sinceNewest / blurWindow) * (estimated ? 0.6 : 1)
        var items: [Item] = []
        var depth = 0.0
        for w in stride(from: started - 1, through: 0, by: -1) {
            if w < started - 1 {
                let elapsed = time - words[w + 1].start
                depth += reduceMotion ? 1 : push(elapsed)
            }
            var extra = 0.0, fade = 1.0
            if let exit {
                extra = reduceMotion ? 0 : 1.6 * easeOut(exit)
                fade = 1 - exit
            }
            let d = depth + extra
            var opacity = Self.opacity(d, reduceMotion: reduceMotion, config: config) * fade
            var punch = 1.0
            if w == started - 1, exit == nil {
                let elapsed = time - words[w].start
                if reduceMotion {
                    opacity *= min(max(elapsed / fadeDuration, 0), 1)
                } else {
                    let p = estimated ? config.punchEstimated : config.punchExact
                    punch = 1 + p.amount * (1 - easeOut(elapsed / p.duration))
                    opacity *= min(max(elapsed / (estimated ? config.appear.estimated : config.appear.exact), 0), 1)
                }
            }
            guard opacity > 0.002 else { continue }
            items.append(Item(line: index, word: w, depth: d, opacity: opacity, punch: punch, motion: motion,
                              side: side(line: index, word: w)))
        }
        return items
    }

    /// Derinliğe göre opaklık: odak 1; her basamakta solar, `maxDepth`'te sıfır.
    static func opacity(_ depth: Double, reduceMotion: Bool = false, config: Config = .focus) -> Double {
        let limit = reduceMotion ? config.reduceMotionDepth : config.maxDepth
        guard depth > 0 else { return 1 }
        if depth < limit - 1 { return 1 - config.fadeStep * depth }
        return max(0, (1 - config.fadeStep * (limit - 1)) * (limit - depth))
    }

    /// Derinliğe göre ölçek: odak 1; bir önceki ~0,63, iki önceki ~0,46, üç önceki ~0,37.
    static func scale(_ depth: Double) -> Double {
        0.3 + 0.7 * exp(-0.75 * max(depth, 0))
    }

    /// Odaktan yukarı uzaklık (odak kelimesinin sıra yüksekliği cinsinden): ölçeğin integrali, böylece küçülen
    /// kelimeler birbirine yaklaşır ve üst üste binmez.
    static func rise(_ depth: Double) -> Double {
        let d = max(depth, 0)
        return 0.3 * d + 0.7 / 0.75 * (1 - exp(-0.75 * d))
    }

    /// Bulanıklık (ek mip düzeyi): odak keskin, bir önceki kelime hâlâ okunur (yarım düzey), sonra her basamakta bir.
    static func blur(_ depth: Double) -> Double {
        let d = max(depth, 0)
        return min(d <= 1 ? d * 0.5 : 0.5 + (d - 1), 2.5)
    }
}
