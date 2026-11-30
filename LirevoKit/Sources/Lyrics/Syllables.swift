// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Dil duyarlı yaklaşık hece sayımı (docs/trd.md §4.2 "Kelime zamanlaması"). Tahmincinin ağırlığıdır; sözlük
/// gerekmez, hata payı kabul edilir.
///
/// - Türkçe: sesli harf sayısı (Türkçede her hecede tek ünlü).
/// - İspanyolca: ünlü grupları; iki güçlü ünlü (a, e, o) yan yanaysa ayrı hece (hiatus), vurgulu í/ú ikili ünlüyü
///   böler; kelime sonundaki `y` ünlüyle birleşir.
/// - İngilizce: ünlü grupları (`y` dahil, kelime başında ünsüz); sondaki sessiz `e`, `-es` (s/x/z/ch/sh/ce/ge
///   sonrası hariç) ve `-ed` (t/d sonrası hariç) düşülür; `-le` hecelidir.
/// - Japonca, Korece, Çince: karakter (mora/hece/ideogram). Küçük kana (ゃ, ュ, ァ…) bir önceki karaktere katılır.
/// - Diğer diller: ünlü grupları (Latin ünlüleri ve aksanlıları).
/// Harf yoksa: rakam başına 1 (en çok 4), değilse 0,5.
public enum Syllables {
    public static func count(_ word: String, language: String?) -> Double {
        // Türkçede İ → i, I → ı; diğer dillerde kalan birleşik nokta (U+0307) atılır.
        let turkish = language.map(primary).map { $0 == "tr" || $0 == "az" } ?? false
        let lowered = turkish ? word.lowercased(with: Locale(identifier: "tr")) : word.lowercased()
        let letters = String(String.UnicodeScalarView(lowered.unicodeScalars.filter { $0.value != 0x0307 })).filter(\.isLetter)
        if letters.isEmpty {
            let digits = word.filter(\.isNumber).count
            return digits > 0 ? Double(min(digits, 4)) : 0.5
        }
        let cjk = letters.unicodeScalars.filter(isCJK).count
        if cjk > 0 {
            let small = letters.unicodeScalars.filter(isSmallKana).count
            let rest = latinCount(String(letters.unicodeScalars.filter { !isCJK($0) }.map(Character.init)), language: language)
            return Double(max(cjk - small, 1)) + rest
        }
        return max(latinCount(letters, language: language), 1)
    }

    private static func latinCount(_ letters: String, language: String?) -> Double {
        guard !letters.isEmpty else { return 0 }
        switch language.map(primary) {
        case "tr", "az": return Double(letters.filter { turkishVowels.contains($0) }.count)
        case "es": return Double(spanish(letters))
        case "en": return Double(english(letters))
        default: return Double(groups(letters, vowels: latinVowels))
        }
    }

    static func primary(_ language: String) -> String {
        String(language.lowercased().prefix { $0.isLetter })
    }

    static let turkishVowels: Set<Character> = ["a", "e", "ı", "i", "o", "ö", "u", "ü", "â", "î", "û"]
    static let latinVowels: Set<Character> = [
        "a", "e", "i", "o", "u", "y", "á", "é", "í", "ó", "ú", "à", "è", "ì", "ò", "ù", "â", "ê", "î", "ô", "û",
        "ä", "ë", "ï", "ö", "ü", "ã", "õ", "å", "æ", "ø", "œ", "ı",
    ]

    static func groups(_ letters: String, vowels: Set<Character>) -> Int {
        var count = 0, previous = false
        for c in letters {
            let v = vowels.contains(c)
            if v && !previous { count += 1 }
            previous = v
        }
        return count
    }

    // MARK: İspanyolca

    private static let strong: Set<Character> = ["a", "e", "o", "á", "é", "ó"]
    private static let weak: Set<Character> = ["i", "u", "ü"]
    private static let accentedWeak: Set<Character> = ["í", "ú"]

    static func spanish(_ letters: String) -> Int {
        let chars = Array(letters)
        func isVowel(_ i: Int) -> Bool {
            let c = chars[i]
            if strong.contains(c) || weak.contains(c) || accentedWeak.contains(c) { return true }
            // Sonda "y" (hoy, muy) önceki ünlüyle ikili ünlü; tek başına "y" bir hece.
            if c == "y" { return chars.count == 1 || (i == chars.count - 1 && i > 0 && isVowel(i - 1)) }
            return false
        }
        var count = 0
        for i in chars.indices where isVowel(i) {
            guard i > 0, isVowel(i - 1) else { count += 1; continue }
            let a = chars[i - 1], b = chars[i]
            // Hiatus: iki güçlü ünlü ya da vurgulu zayıf ünlü.
            if (strong.contains(a) && strong.contains(b)) || accentedWeak.contains(a) || accentedWeak.contains(b) { count += 1 }
        }
        // "que", "qui", "gue", "gui": u okunmaz ama ikili ünlü kuralı zaten tek sayar.
        return count
    }

    // MARK: İngilizce

    private static let englishVowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

    static func english(_ letters: String) -> Int {
        var chars = Array(letters)
        // Kelime başındaki y ünsüzdür (yes, you).
        if chars.first == "y", chars.count > 1 { chars[0] = "j" }
        var count = groups(String(chars), vowels: englishVowels)
        let word = String(chars)
        func consonant(_ c: Character?) -> Bool { c.map { !englishVowels.contains($0) } ?? false }
        if count > 1 {
            if word.hasSuffix("e"), !word.hasSuffix("le") || !consonant(chars.dropLast(2).last),
               !word.hasSuffix("ee"), consonant(chars.dropLast().last) {
                count -= 1                                       // make, time, love (sessiz e)
            } else if word.hasSuffix("es"), consonant(chars.dropLast(2).last),
                      !["s", "x", "z"].contains(chars.dropLast(2).last!), !word.hasSuffix("ches"), !word.hasSuffix("shes"),
                      !word.hasSuffix("ces"), !word.hasSuffix("ges") {
                count -= 1                                       // makes, times (ama boxes, kisses)
            } else if word.hasSuffix("ed"), consonant(chars.dropLast(2).last), !["t", "d"].contains(chars.dropLast(2).last!) {
                count -= 1                                       // loved, called (ama wanted, needed)
            }
        }
        return max(count, 1)
    }

    // MARK: Yazı sistemleri

    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF,                   // hiragana, katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,  // ideogramlar
             0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F,  // Hangul
             0xFF66...0xFF9F:                                   // yarım genişlik katakana
            return true
        default:
            return false
        }
    }

    /// Küçük kana: bir önceki karakterle tek mora (きゃ, ファ). `っ`/`ッ` kendi morasıdır, dahil değil.
    static func isSmallKana(_ s: Unicode.Scalar) -> Bool {
        let small: Set<UInt32> = [
            0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3083, 0x3085, 0x3087, 0x308E,
            0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30E3, 0x30E5, 0x30E7, 0x30EE,
        ]
        return small.contains(s.value)
    }
}
