// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Testler için telifsiz, program üretimi 20 kapak (M2-T7 kabul ölçütü). Her biri PNG verisi.
enum SyntheticCovers {
    typealias RGB = (Double, Double, Double)

    struct Cover: Sendable, CustomStringConvertible {
        let name: String
        let data: Data
        let expectMonochrome: Bool?
        var description: String { name }
    }

    static let size = 300

    static func render(_ draw: (CGContext, Int) -> Void, opaque: Bool = true) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if !opaque { context.clear(CGRect(x: 0, y: 0, width: size, height: size)) }
        draw(context, size)
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func fill(_ c: CGContext, _ rgb: RGB, _ rect: CGRect) {
        c.setFillColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        c.fill(rect)
    }

    static func full(_ s: Int) -> CGRect { CGRect(x: 0, y: 0, width: s, height: s) }

    static func gradient(_ c: CGContext, _ s: Int, _ from: RGB, _ to: RGB) {
        for x in 0..<s {
            let t = Double(x) / Double(s - 1)
            fill(c, (from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t, from.2 + (to.2 - from.2) * t),
                 CGRect(x: x, y: 0, width: 1, height: s))
        }
    }

    static let all: [Cover] = [
        Cover(name: "01 düz kırmızı", data: render { c, s in fill(c, (0.85, 0.1, 0.12), full(s)) }, expectMonochrome: false),
        Cover(name: "02 koyu lacivert", data: render { c, s in fill(c, (0.05, 0.08, 0.25), full(s)) }, expectMonochrome: false),
        Cover(name: "03 beyaz", data: render { c, s in fill(c, (1, 1, 1), full(s)) }, expectMonochrome: true),
        Cover(name: "04 siyah", data: render { c, s in fill(c, (0, 0, 0), full(s)) }, expectMonochrome: true),
        Cover(name: "05 gri degrade", data: render { c, s in gradient(c, s, (0.05, 0.05, 0.05), (0.95, 0.95, 0.95)) }, expectMonochrome: true),
        Cover(name: "06 kırmızı/mavi yarım", data: render { c, s in
            fill(c, (0.9, 0.15, 0.1), CGRect(x: 0, y: 0, width: s / 2, height: s))
            fill(c, (0.1, 0.25, 0.9), CGRect(x: s / 2, y: 0, width: s - s / 2, height: s))
        }, expectMonochrome: false),
        Cover(name: "07 turuncu %80 + camgöbeği", data: render { c, s in
            fill(c, (0.95, 0.55, 0.1), full(s))
            fill(c, (0.0, 0.6, 0.6), CGRect(x: 0, y: 0, width: s, height: s / 5))
        }, expectMonochrome: false),
        Cover(name: "08 yeşil + küçük sarı kare", data: render { c, s in
            fill(c, (0.1, 0.45, 0.2), full(s))
            fill(c, (1.0, 0.9, 0.1), CGRect(x: s / 3, y: s / 3, width: s * 7 / 30, height: s * 7 / 30))
        }, expectMonochrome: false),
        Cover(name: "09 mor→pembe degrade", data: render { c, s in gradient(c, s, (0.35, 0.1, 0.6), (0.95, 0.4, 0.7)) }, expectMonochrome: false),
        Cover(name: "10 renkli gürültü", data: render { c, s in
            var state: UInt64 = 7
            func next() -> Double {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Double(state >> 11) / Double(1 << 53)
            }
            for y in stride(from: 0, to: s, by: 10) {
                for x in stride(from: 0, to: s, by: 10) { fill(c, (next(), next(), next()), CGRect(x: x, y: y, width: 10, height: 10)) }
            }
        }, expectMonochrome: false),
        Cover(name: "11 pastel pembe", data: render { c, s in fill(c, (0.98, 0.85, 0.88), full(s)) }, expectMonochrome: nil),
        Cover(name: "12 koyu kahve + altın", data: render { c, s in
            fill(c, (0.2, 0.12, 0.07), full(s))
            fill(c, (0.85, 0.65, 0.2), CGRect(x: s / 4, y: s / 4, width: s / 2, height: s / 6))
        }, expectMonochrome: false),
        Cover(name: "13 siyah + neon çizgiler", data: render { c, s in
            fill(c, (0.02, 0.02, 0.03), full(s))
            for y in stride(from: 0, to: s, by: 30) { fill(c, (0.0, 0.95, 0.95), CGRect(x: 0, y: y, width: s, height: 3)) }
        }, expectMonochrome: nil),
        Cover(name: "14 beyaz + küçük kırmızı daire", data: render { c, s in
            fill(c, (0.97, 0.97, 0.96), full(s))
            c.setFillColor(red: 0.9, green: 0.1, blue: 0.15, alpha: 1)
            c.fillEllipse(in: CGRect(x: s / 2 - 30, y: s / 2 - 30, width: 60, height: 60))
        }, expectMonochrome: nil),
        Cover(name: "15 sepya", data: render { c, s in gradient(c, s, (0.3, 0.25, 0.2), (0.85, 0.78, 0.68)) }, expectMonochrome: nil),
        Cover(name: "16 dört çeyrek", data: render { c, s in
            let h = s / 2
            fill(c, (0.9, 0.1, 0.1), CGRect(x: 0, y: 0, width: h, height: h))
            fill(c, (0.1, 0.7, 0.2), CGRect(x: h, y: 0, width: h, height: h))
            fill(c, (0.1, 0.2, 0.9), CGRect(x: 0, y: h, width: h, height: h))
            fill(c, (0.95, 0.85, 0.1), CGRect(x: h, y: h, width: h, height: h))
        }, expectMonochrome: false),
        Cover(name: "17 koyu mavi + beyaz çizgiler", data: render { c, s in
            fill(c, (0.05, 0.1, 0.4), full(s))
            for x in stride(from: 0, to: s, by: 25) { fill(c, (1, 1, 1), CGRect(x: x, y: 0, width: 4, height: s)) }
        }, expectMonochrome: false),
        Cover(name: "18 haki", data: render { c, s in fill(c, (0.42, 0.42, 0.25), full(s)) }, expectMonochrome: false),
        Cover(name: "19 macenta + limon", data: render { c, s in
            fill(c, (0.85, 0.1, 0.6), full(s))
            fill(c, (0.6, 0.95, 0.1), CGRect(x: 0, y: 0, width: s, height: s / 3))
        }, expectMonochrome: false),
        Cover(name: "20 saydam zemin + kırmızı", data: render({ c, s in
            fill(c, (0.85, 0.1, 0.12), CGRect(x: s / 4, y: s / 4, width: s / 2, height: s / 2))
        }, opaque: false), expectMonochrome: false),
    ]
}
