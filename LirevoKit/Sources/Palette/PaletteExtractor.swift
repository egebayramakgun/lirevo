// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO

/// Kapaktan çıkarılan üç rol (docs/trd.md §4.3). Önbelleğe bu hâliyle yazılır (`palette_cache`).
public struct ExtractedPalette: Sendable, Equatable {
    public var primary: OKLab
    public var highlight: OKLab
    public var secondary: OKLab
    public var isMonochrome: Bool

    public init(primary: OKLab, highlight: OKLab, secondary: OKLab, isMonochrome: Bool) {
        self.primary = primary
        self.highlight = highlight
        self.secondary = secondary
        self.isMonochrome = isMonochrome
    }
}

public enum PaletteError: Error, Equatable {
    case undecodableImage
}

/// Kapaktan palet çıkarır: 64×64'e küçült → OKLab'da k-means (k = 5, 8 iterasyon, deterministik başlangıç) →
/// küme ağırlığı × kroma ile puanla (docs/trd.md §4.3). Aynı görüntü baytları her zaman aynı sonucu verir.
public enum PaletteExtractor {
    public static let sampleSize = 64
    static let clusterCount = 5
    static let iterations = 8
    /// Ağırlıklı ortalama kroması bunun altındaki kapak monokromdur.
    static let monochromeChroma = 0.035
    /// `highlight` ile `primary` arasındaki en küçük fark (CIE76 ΔE).
    static let highlightMinDeltaE = 25.0
    /// Puanlamaya girecek en küçük küme ağırlığı (gürültü kümelerini eler).
    static let minClusterWeight = 0.02

    /// Görüntü verisinden (JPEG/PNG/TIFF/HEIC…) palet çıkarır.
    public static func extract(imageData: Data) throws -> ExtractedPalette {
        guard let pixels = samplePixels(imageData) else { throw PaletteError.undecodableImage }
        return extract(pixels: pixels)
    }

    /// Örneklenmiş piksellerden (OKLab) palet çıkarır; testler ve önceden örneklenmiş görüntüler için.
    public static func extract(pixels: [OKLab]) -> ExtractedPalette {
        precondition(!pixels.isEmpty)
        let clusters = kMeans(pixels)
        let total = Double(pixels.count)
        let meanChroma = clusters.reduce(0) { $0 + $1.center.chroma * Double($1.count) } / total
        let isMonochrome = meanChroma < monochromeChroma

        let candidates = clusters.filter { Double($0.count) / total >= minClusterWeight }
        func score(_ c: Cluster) -> Double { Double(c.count) / total * (c.center.chroma + 0.01) }
        // Monokromda kroma anlamsız: en ağır küme.
        let primaryCluster = isMonochrome
            ? candidates.max { $0.count < $1.count }!
            : candidates.max { score($0) < score($1) }!
        let primary = primaryCluster.center

        // highlight: primary'den ΔE ≥ 25 olanlar arasında en canlı (kroma, eşitlikte ağırlık).
        let distinct = candidates.filter { $0.center.deltaE76(to: primary) >= highlightMinDeltaE }
        let highlight: OKLab
        if let vivid = distinct.max(by: { ($0.center.chroma, $0.count) < ($1.center.chroma, $1.count) }) {
            highlight = vivid.center
        } else {
            // Kapakta yeterince farklı renk yok: primary'nin tonunda daha açık ve canlı bir türev.
            highlight = primary.with(L: primary.L < 0.6 ? 0.82 : 0.62, chroma: max(primary.chroma * 1.25, primary.chroma)).clampedToSRGB()
        }

        // secondary: en düşük kromalı kayda değer küme; yoksa primary tonunda nötr.
        let secondary = candidates.filter { $0.center != primary }.min {
            ($0.center.chroma, -$0.count) < ($1.center.chroma, -$1.count)
        }?.center ?? primary.with(chroma: min(primary.chroma, 0.04))

        return ExtractedPalette(primary: primary, highlight: highlight, secondary: secondary, isMonochrome: isMonochrome)
    }

    // MARK: Örnekleme

    /// Görüntüyü 64×64 sRGB'ye küçültüp OKLab piksellere çevirir. Tamamen saydam pikseller atlanır.
    static func samplePixels(_ data: Data) -> [OKLab]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let size = sampleSize
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard drawn else { return nil }
        var pixels: [OKLab] = []
        pixels.reserveCapacity(size * size)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Double(bytes[i + 3]) / 255
            guard alpha > 0.1 else { continue }
            // Önceden çarpılmış alfayı geri al.
            let rgb = SIMD3(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / (255 * alpha)
            pixels.append(OKLab(sRGB: SIMD3(min(rgb.x, 1), min(rgb.y, 1), min(rgb.z, 1))))
        }
        return pixels.isEmpty ? nil : pixels
    }

    // MARK: k-means

    struct Cluster: Equatable {
        var center: OKLab
        var count: Int
    }

    /// Deterministik k-means: ilk merkez piksellerin ortalaması, sonrakiler mevcut merkezlere en uzak piksel
    /// (rastgelelik yok). Boş kalan küme atılır.
    static func kMeans(_ pixels: [OKLab]) -> [Cluster] {
        var centers: [OKLab] = []
        let mean = pixels.reduce(SIMD3<Double>(0, 0, 0)) { $0 + SIMD3($1.L, $1.a, $1.b) } / Double(pixels.count)
        centers.append(OKLab(L: mean.x, a: mean.y, b: mean.z))
        var nearest = pixels.map { $0.distance(to: centers[0]) }
        while centers.count < clusterCount {
            guard let index = nearest.indices.max(by: { nearest[$0] < nearest[$1] }), nearest[index] > 1e-4 else { break }
            centers.append(pixels[index])
            for i in pixels.indices { nearest[i] = min(nearest[i], pixels[i].distance(to: pixels[index])) }
        }

        var assignment = [Int](repeating: 0, count: pixels.count)
        for _ in 0..<iterations {
            for (i, p) in pixels.enumerated() {
                var best = 0, bestDistance = Double.infinity
                for (c, center) in centers.enumerated() {
                    let d = p.distance(to: center)
                    if d < bestDistance { bestDistance = d; best = c }
                }
                assignment[i] = best
            }
            var sums = [SIMD3<Double>](repeating: .zero, count: centers.count)
            var counts = [Int](repeating: 0, count: centers.count)
            for (i, p) in pixels.enumerated() {
                sums[assignment[i]] += SIMD3(p.L, p.a, p.b)
                counts[assignment[i]] += 1
            }
            for c in centers.indices where counts[c] > 0 {
                let s = sums[c] / Double(counts[c])
                centers[c] = OKLab(L: s.x, a: s.y, b: s.z)
            }
        }
        var counts = [Int](repeating: 0, count: centers.count)
        for a in assignment { counts[a] += 1 }
        return centers.indices.filter { counts[$0] > 0 }.map { Cluster(center: centers[$0], count: counts[$0]) }
    }
}
