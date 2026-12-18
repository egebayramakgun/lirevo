// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Sahne (preset): statik görünüm ve hareket ayarları (docs/backend_schema.md §4, M6-T3). `.lirevoscene` dosyası.
///
/// Çözme kuralları: bilinmeyen alanlar yok sayılır, eksik alanlar varsayılanla dolar. Sınır dışı sayı, bilinmeyen
/// enum değeri ya da bozuk renk `SceneFileError.invalid` verir; desteklenenden yüksek `schema` reddedilir.
public struct Scene: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchema = 1
    public static let fileExtension = "lirevoscene"

    public var schema = Scene.currentSchema
    public var id: String
    public var name: String
    public var builtin = false
    public var lyrics = Lyrics()
    public var rim = Rim()
    public var card = Card()
    public var color = Color()
    public var motion = Motion()

    public init(id: String, name: String, builtin: Bool = false, lyrics: Lyrics = Lyrics(), rim: Rim = Rim(),
                card: Card = Card(), color: Color = Color(), motion: Motion = Motion()) {
        self.id = id
        self.name = name
        self.builtin = builtin
        self.lyrics = lyrics
        self.rim = rim
        self.card = card
        self.color = color
        self.motion = motion
    }

    // MARK: Bölümler

    public struct Lyrics: Codable, Sendable, Equatable {
        public enum Style: String, Codable, Sendable, CaseIterable {
            case ship, fisheye, visual, focus, collage, constellation

            /// Eski `fisheyeVisual` (kaldırıldı, 2026-12-13) Fisheye olarak okunur.
            public init?(setting: String) {
                if setting == "fisheyeVisual" { self = .fisheye; return }
                self.init(rawValue: setting)
            }
        }
        public enum Font: String, Codable, Sendable, CaseIterable { case sfProDisplay, sfProRounded, newYork, sfMono }
        public enum Weight: String, Codable, Sendable, CaseIterable { case regular, medium, semibold, bold, heavy }
        public enum Size: String, Codable, Sendable, CaseIterable { case S, M, L, XL }
        public enum Position: String, Codable, Sendable, CaseIterable { case center, bottom, bottomLeft, bottomRight }

        public struct Icons: Codable, Sendable, Equatable {
            public var enabled = true
            public var preferEmoji = false
            public init(enabled: Bool = true, preferEmoji: Bool = false) { self.enabled = enabled; self.preferEmoji = preferEmoji }
        }

        public struct Translation: Codable, Sendable, Equatable {
            public var enabled = false
            public var targetLang = "en"
            public init(enabled: Bool = false, targetLang: String = "en") { self.enabled = enabled; self.targetLang = targetLang }
        }

        public var enabled = true
        public var style = Style.visual
        public var font = Font.sfProRounded
        public var weight = Weight.semibold
        public var size = Size.L
        public var position = Position.center
        public var icons = Icons()
        public var translation = Translation()
        public var romanize = false

        public init(enabled: Bool = true, style: Style = .visual, font: Font = .sfProRounded, weight: Weight = .semibold,
                    size: Size = .L, position: Position = .center, icons: Icons = Icons(), translation: Translation = Translation(),
                    romanize: Bool = false) {
            self.enabled = enabled
            self.style = style
            self.font = font
            self.weight = weight
            self.size = size
            self.position = position
            self.icons = icons
            self.translation = translation
            self.romanize = romanize
        }
    }

    public struct Rim: Codable, Sendable, Equatable {
        public struct Gradient: Codable, Sendable, Equatable {
            /// 1 ya da 2 renk.
            public var stops = 2
            /// Birincil rengin payı 0…1.
            public var ratio = 0.6
            public init(stops: Int = 2, ratio: Double = 0.6) { self.stops = stops; self.ratio = ratio }
        }

        public var enabled = true
        public var animation = RimAnimationMode.musicSync
        public var gradient = Gradient()
        /// pt, 1…120.
        public var thickness = 12.0
        /// 0…100.
        public var glow = 55.0
        /// 0…100.
        public var intensity = 80.0
        public var softFlash = true
        public var flashLimit = true

        public init(enabled: Bool = true, animation: RimAnimationMode = .musicSync, gradient: Gradient = Gradient(),
                    thickness: Double = 12, glow: Double = 55, intensity: Double = 80, softFlash: Bool = true, flashLimit: Bool = true) {
            self.enabled = enabled
            self.animation = animation
            self.gradient = gradient
            self.thickness = thickness
            self.glow = glow
            self.intensity = intensity
            self.softFlash = softFlash
            self.flashLimit = flashLimit
        }
    }

    public struct Card: Codable, Sendable, Equatable {
        public enum Show: String, Codable, Sendable, CaseIterable { case never, lockedAndStage, always }
        public enum Position: String, Codable, Sendable, CaseIterable { case bottomCenter, bottomLeft, bottomRight }
        public enum Size: String, Codable, Sendable, CaseIterable { case compact, wide }

        public var show = Show.lockedAndStage
        public var position = Position.bottomCenter
        public var size = Size.compact
        public var controls = true

        public init(show: Show = .lockedAndStage, position: Position = .bottomCenter, size: Size = .compact, controls: Bool = true) {
            self.show = show
            self.position = position
            self.size = size
            self.controls = controls
        }
    }

    public struct Color: Codable, Sendable, Equatable {
        public enum Mode: String, Codable, Sendable, CaseIterable { case album, manual }

        /// Elle renkler, `#RRGGBB` (sRGB).
        public struct Manual: Codable, Sendable, Equatable {
            public var lyric = "#F5F5F7"
            public var highlight = "#FF6B9A"
            public var secondary = "#8E8E93"
            public var rimPrimary = "#FF6B9A"
            public var rimSecondary = "#6B8BFF"
            public init() {}

            var all: [(String, String)] {
                [("lyric", lyric), ("highlight", highlight), ("secondary", secondary), ("rimPrimary", rimPrimary),
                 ("rimSecondary", rimSecondary)]
            }
        }

        public var mode = Mode.album
        /// Albüm renklerinin doygunluk ayarı, −0,5…0,5.
        public var saturationBoost = 0.0
        public var manual = Manual()

        public init(mode: Mode = .album, saturationBoost: Double = 0, manual: Manual = Manual()) {
            self.mode = mode
            self.saturationBoost = saturationBoost
            self.manual = manual
        }
    }

    public struct Motion: Codable, Sendable, Equatable {
        public var beatWeight = 0.7
        public var wordWeight = 0.4
        /// Ship duvarının yavaş sallanması.
        public var drift = true

        public init(beatWeight: Double = 0.7, wordWeight: Double = 0.4, drift: Bool = true) {
            self.beatWeight = beatWeight
            self.wordWeight = wordWeight
            self.drift = drift
        }
    }
}

extension RimAnimationMode: Codable {}

// MARK: - Eksik alanlar varsayılanla (bilinmeyenler zaten yok sayılır)

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) throws -> T { try decodeIfPresent(T.self, forKey: key) ?? fallback }
}

extension Scene {
    enum CodingKeys: String, CodingKey { case schema, id, name, builtin, lyrics, rim, card, color, motion }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.value(.schema, Scene.currentSchema)
        // Sürüm, içeriğin geri kalanı okunmadan denetlenir (yeni sürümün alanları bu sürümde geçersiz olabilir).
        guard schema <= Scene.currentSchema else { throw SceneFileError.unsupportedSchema(schema) }
        id = try c.decode(String.self, forKey: .id)
        name = try c.value(.name, "")
        builtin = try c.value(.builtin, false)
        lyrics = try c.value(.lyrics, Lyrics())
        rim = try c.value(.rim, Rim())
        card = try c.value(.card, Card())
        color = try c.value(.color, Color())
        motion = try c.value(.motion, Motion())
    }
}

extension Scene.Lyrics {
    enum CodingKeys: String, CodingKey { case enabled, style, font, weight, size, position, icons, translation, romanize }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        if let raw = try c.decodeIfPresent(String.self, forKey: .style) {
            guard let parsed = Style(setting: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .style, in: c, debugDescription: "unknown style \(raw)")
            }
            style = parsed
        } else {
            style = .visual
        }
        font = try c.value(.font, .sfProRounded)
        weight = try c.value(.weight, .semibold)
        size = try c.value(.size, .L)
        position = try c.value(.position, .center)
        icons = try c.value(.icons, Icons())
        translation = try c.value(.translation, Translation())
        romanize = try c.value(.romanize, false)
    }
}

extension Scene.Lyrics.Icons {
    enum CodingKeys: String, CodingKey { case enabled, preferEmoji }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        preferEmoji = try c.value(.preferEmoji, false)
    }
}

extension Scene.Lyrics.Translation {
    enum CodingKeys: String, CodingKey { case enabled, targetLang }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, false)
        targetLang = try c.value(.targetLang, "en")
    }
}

extension Scene.Rim {
    enum CodingKeys: String, CodingKey { case enabled, animation, gradient, thickness, glow, intensity, softFlash, flashLimit }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.value(.enabled, true)
        animation = try c.value(.animation, .musicSync)
        gradient = try c.value(.gradient, Gradient())
        thickness = try c.value(.thickness, 12)
        glow = try c.value(.glow, 55)
        intensity = try c.value(.intensity, 80)
        softFlash = try c.value(.softFlash, true)
        flashLimit = try c.value(.flashLimit, true)
    }
}

extension Scene.Rim.Gradient {
    enum CodingKeys: String, CodingKey { case stops, ratio }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stops = try c.value(.stops, 2)
        ratio = try c.value(.ratio, 0.6)
    }
}

extension Scene.Card {
    enum CodingKeys: String, CodingKey { case show, position, size, controls }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = try c.value(.show, .lockedAndStage)
        position = try c.value(.position, .bottomCenter)
        size = try c.value(.size, .compact)
        controls = try c.value(.controls, true)
    }
}

extension Scene.Color {
    enum CodingKeys: String, CodingKey { case mode, saturationBoost, manual }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.value(.mode, .album)
        saturationBoost = try c.value(.saturationBoost, 0)
        manual = try c.value(.manual, Manual())
    }
}

extension Scene.Color.Manual {
    enum CodingKeys: String, CodingKey { case lyric, highlight, secondary, rimPrimary, rimSecondary }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Scene.Color.Manual()
        lyric = try c.value(.lyric, d.lyric)
        highlight = try c.value(.highlight, d.highlight)
        secondary = try c.value(.secondary, d.secondary)
        rimPrimary = try c.value(.rimPrimary, d.rimPrimary)
        rimSecondary = try c.value(.rimSecondary, d.rimSecondary)
    }
}

extension Scene.Motion {
    enum CodingKeys: String, CodingKey { case beatWeight, wordWeight, drift }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        beatWeight = try c.value(.beatWeight, 0.7)
        wordWeight = try c.value(.wordWeight, 0.4)
        drift = try c.value(.drift, true)
    }
}

// MARK: - Doğrulama ve dosya biçimi

public enum SceneFileError: Error, Equatable, Sendable {
    /// Dosya bu sürümden yeni (`schema` > `Scene.currentSchema`): kullanıcıya "uygulamayı güncelle" denir.
    case unsupportedSchema(Int)
    /// Geçersiz alanlar (yol, ör. `rim.thickness`).
    case invalid([String])
    /// JSON değil ya da zorunlu alan (`id`) yok.
    case unreadable
}

extension Scene {
    /// Sınır ve biçim denetimi; geçersiz alanların yolları.
    public func validationErrors() -> [String] {
        var errors: [String] = []
        func check(_ ok: Bool, _ path: String) { if !ok { errors.append(path) } }
        check(!id.trimmingCharacters(in: .whitespaces).isEmpty, "id")
        check((1...120).contains(rim.thickness), "rim.thickness")
        check((0...100).contains(rim.glow), "rim.glow")
        check((0...100).contains(rim.intensity), "rim.intensity")
        check((1...2).contains(rim.gradient.stops), "rim.gradient.stops")
        check((0...1).contains(rim.gradient.ratio), "rim.gradient.ratio")
        check((0...1).contains(motion.beatWeight), "motion.beatWeight")
        check((0...1).contains(motion.wordWeight), "motion.wordWeight")
        check((-0.5...0.5).contains(color.saturationBoost), "color.saturationBoost")
        for (key, hex) in color.manual.all { check(Self.isHexColor(hex), "color.manual.\(key)") }
        return errors
    }

    static func isHexColor(_ s: String) -> Bool {
        s.count == 7 && s.hasPrefix("#") && s.dropFirst().allSatisfy(\.isHexDigit)
    }

    /// `.lirevoscene` içeriğini çözer ve doğrular.
    public static func decode(_ data: Data) throws -> Scene {
        let scene: Scene
        do {
            scene = try JSONDecoder().decode(Scene.self, from: data)
        } catch let error as SceneFileError {
            throw error
        } catch let DecodingError.dataCorrupted(context) where !context.codingPath.isEmpty {
            throw SceneFileError.invalid([context.codingPath.map(\.stringValue).joined(separator: ".")])
        } catch {
            throw SceneFileError.unreadable
        }
        let errors = scene.validationErrors()
        guard errors.isEmpty else { throw SceneFileError.invalid(errors) }
        return scene
    }

    /// Okunabilir, kararlı sıralı JSON.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// `Scene` adı SwiftUI'nin `Scene` protokolüyle, `SceneEngine.Scene` yazımı da modüldeki `SceneEngine` sınıfıyla
/// çakışır. SwiftUI ile birlikte kullanan dosyalar bu adı kullanır.
public typealias LirevoScene = Scene
