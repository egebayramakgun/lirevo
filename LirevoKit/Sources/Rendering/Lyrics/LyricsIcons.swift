// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreText
import Language
import Lyrics
import Metal

/// Satır sonundaki bir simge (M5-T12 Fisheye Visual).
public struct LineIcon: Sendable, Equatable {
    /// Simgenin bağlı olduğu kelime (pop bu kelime söylenince).
    public var wordIndex: Int
    /// SF Symbol adı; `nil` ise emoji.
    public var symbol: String?
    public var emoji: String

    public init(wordIndex: Int, symbol: String?, emoji: String) {
        self.wordIndex = wordIndex
        self.symbol = symbol
        self.emoji = emoji
    }
}

/// Bir parçanın satır satır simgeleri.
public struct LyricsIconSet: Sendable, Equatable {
    public var trackID: String
    public var lines: [[LineIcon]]

    /// Satır başına en çok iki simge (ui_ux_brief §7.2 "simgeler satır sonunda").
    public static let maxPerLine = 2

    public init(trackID: String, lines: [[LineIcon]]) {
        self.trackID = trackID
        self.lines = lines
    }

    /// Eşleyici sonucundan: her satırda farklı kavramların ilk eşleşmeleri, kelime sırasıyla. `preferEmoji`
    /// (`icons.preferEmoji`) açıksa SF Symbol yerine emoji.
    public static func make(trackID: String, matches: [[SymbolMatch?]], preferEmoji: Bool) -> LyricsIconSet {
        let lines = matches.map { row -> [LineIcon] in
            var seen = Set<String>()
            var icons: [LineIcon] = []
            for (index, match) in row.enumerated() {
                guard let match, icons.count < maxPerLine, seen.insert(match.concept).inserted else { continue }
                icons.append(LineIcon(wordIndex: index, symbol: preferEmoji ? nil : match.symbol, emoji: match.emoji))
            }
            return icons
        }
        return LyricsIconSet(trackID: trackID, lines: lines)
    }

    public func icons(forLine index: Int) -> [LineIcon] {
        lines.indices.contains(index) ? lines[index] : []
    }
}

/// Simgenin bir andaki görünümü (ui_ux_brief §7.2): aktif satırda kelimesi söylenince 1,2× "pop" (yay, 220 ms);
/// geçmiş satırda 1× ve %40 opak; gelecek satırda ve henüz söylenmemiş kelimede gizli.
enum IconPop {
    static let activeScale = 1.2
    static let pastOpacity = 0.4
    static let response = 0.22
    static let damping = 0.55

    /// 0'dan `activeScale`'e aşmalı yay (ilk ~220 ms'de tepe, sonra yerleşir).
    static func popScale(_ elapsed: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        guard elapsed < 1 else { return activeScale }
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let omegaD = omega * (1 - damping * damping).squareRoot()
        let x = 1 - exp(-decay * elapsed) * (cos(omegaD * elapsed) + decay / omegaD * sin(omegaD * elapsed))
        return activeScale * x
    }

    /// (ölçek, opaklık); gizliyse opaklık 0. `inFocus`: satır bitmiş ama hâlâ ortada (boşlukta odakta kalan satır);
    /// simge kelimeleri gibi tam parlaklıkta kalır, satır odaktan çıkınca %40'a iner (M7 elle test bulgusu: satır
    /// kaybolmadan simge sönüyordu).
    /// `reduceMotion`: pop yok, simge doğrudan son boyutunda (docs/ui_ux_brief.md §8).
    static func state(_ icon: LineIcon, line: LyricLine, lineIndex: Int, frame: LyricsFrame, inFocus: Bool = false,
                      reduceMotion: Bool = false) -> (scale: Double, opacity: Double) {
        if frame.lineIndex == lineIndex {
            guard let active = frame.wordIndex, active >= icon.wordIndex else { return (0, 0) }
            if reduceMotion { return (activeScale, 1) }
            let start = line.words.indices.contains(icon.wordIndex) ? line.words[icon.wordIndex].start : line.start
            return (popScale(frame.time - start), 1)
        }
        if frame.time >= line.end { return inFocus ? (activeScale, 1) : (1, pastOpacity) }
        return (0, 0)
    }
}

/// Simge dokuları: SF Symbol beyaz şablon (renk shader'da), emoji kendi renkleriyle. Önceden çarpılmış RGBA, mipmap'li.
@MainActor
final class IconTextures {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var cache: [String: (texture: MTLTexture, isTemplate: Bool)] = [:]

    init(device: MTLDevice, queue: MTLCommandQueue) {
        self.device = device
        self.queue = queue
    }

    func texture(for icon: LineIcon, side: Int) -> (texture: MTLTexture, isTemplate: Bool)? {
        let key = "\(icon.symbol ?? icon.emoji)|\(side)"
        if let hit = cache[key] { return hit }
        guard let (pixels, isTemplate) = Self.rasterize(icon, side: side) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: true)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: side * 4)
        }
        if let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            buffer.commit()
        }
        if cache.count > 64 { cache.removeAll() }
        cache[key] = (texture, isTemplate)
        return (texture, isTemplate)
    }

    /// Kare RGBA (önceden çarpılmış, ilk satır üstte). SF Symbol bulunamazsa emojiye düşer.
    static func rasterize(_ icon: LineIcon, side: Int) -> ([UInt8], Bool)? {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var isTemplate = false
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let box = CGRect(x: 0, y: 0, width: side, height: side)
            if let name = icon.symbol,
               let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: CGFloat(side) * 0.72, weight: .semibold)) {
                // Oranı koruyarak ortala, sonra beyaz şablon (alfa korunur).
                let size = image.size
                let fit = min(CGFloat(side) / max(size.width, 1), CGFloat(side) / max(size.height, 1), 1)
                let rect = CGRect(x: (CGFloat(side) - size.width * fit) / 2, y: (CGFloat(side) - size.height * fit) / 2,
                                  width: size.width * fit, height: size.height * fit)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                image.draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
                context.setBlendMode(.sourceIn)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(box)
                isTemplate = true
            } else {
                let font = CTFontCreateWithName("AppleColorEmoji" as CFString, CGFloat(side) * 0.78, nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: icon.emoji, attributes: [.font: font]))
                let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                context.textPosition = CGPoint(x: (CGFloat(side) - bounds.width) / 2 - bounds.minX,
                                               y: (CGFloat(side) - bounds.height) / 2 - bounds.minY)
                CTLineDraw(line, context)
            }
            return true
        }
        return ok ? (pixels, isTemplate) : nil
    }
}
