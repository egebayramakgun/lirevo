// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import NaturalLanguage

/// Söz kelimesini tohum sözlükte aranacak biçimlere çevirir (M5-T13).
///
/// - Ortak: dile göre küçük harf (Türkçede İ→i, I→ı), baştaki/sondaki noktalama ve kesme işaretinden sonrası
///   ("aşk'ım" → "aşk", "love's" → "love") atılır.
/// - İngilizce: NLTagger lemma ("eyes" → "eye", "burning" → "burn"), yoksa basit ek soyma (-s, -es, -ies, -ing, -ed).
/// - Türkçe: ek soyan küçük kök bulucu. Adaylar en fazla üç ek soyarak üretilir ve yalnız sözlükte tam eşleşen kök
///   kabul edilir (önek eşleşmesi yok). Kökte ünsüz yumuşaması geri alınır (kalb→kalp, ağac→ağaç, kitab→kitap,
///   yüreğ→yürek) ve kaynaştırma y'si düşürülür (suyu → su). 1–2 harfli köklerde yalnız iyelik/hâl ekleri kabul edilir
///   ("elma" ↛ "el"). Tam bir biçimbilim değildir; amaç sık biçimleri yanlış eşleşme üretmeden yakalamak.
public enum WordNormalizer {
    /// Dile göre küçük harf.
    public static func lowercased(_ word: String, language: String) -> String {
        word.lowercased(with: Locale(identifier: language == "tr" ? "tr_TR" : "en_US"))
            .replacingOccurrences(of: "\u{0307}", with: "")
    }

    /// Noktalamadan arınmış küçük harf yüzey biçimi (önbellek anahtarı).
    public static func surface(_ word: String, language: String) -> String {
        var text = lowercased(word, language: language)
        if let apostrophe = text.firstIndex(where: { $0 == "'" || $0 == "’" }), apostrophe != text.startIndex {
            text = String(text[..<apostrophe])
        }
        return text.trimmingCharacters(in: CharacterSet.letters.inverted)
    }

    /// Tohumda aranacak adaylar, öncelik sırasıyla (ilki yüzey biçim).
    public static func candidates(_ word: String, language: String) -> [String] {
        let surface = surface(word, language: language)
        guard !surface.isEmpty else { return [] }
        switch language {
        case "tr": return [surface] + turkishStems(surface)
        case "en": return unique([surface] + englishLemmas(surface))
        default: return [surface]
        }
    }

    // MARK: İngilizce

    static func englishLemmas(_ word: String) -> [String] {
        var result: [String] = []
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = word
        tagger.setLanguage(.english, range: word.startIndex..<word.endIndex)
        if let lemma = tagger.tag(at: word.startIndex, unit: .word, scheme: .lemma).0?.rawValue.lowercased(), lemma != word {
            result.append(lemma)
        }
        for (suffix, replacement) in [("ies", "y"), ("es", ""), ("s", ""), ("ing", ""), ("ing", "e"), ("ed", ""), ("ed", "e")]
        where word.count > suffix.count + 2 && word.hasSuffix(suffix) {
            result.append(String(word.dropLast(suffix.count)) + replacement)
        }
        return result
    }

    // MARK: Türkçe

    /// İyelik ve hâl ekleri: kısa köklerde (1–2 harf) yalnız bunlar soyulur.
    static let nominalSuffixes: Set<String> = [
        "im", "ım", "um", "üm", "in", "ın", "un", "ün", "i", "ı", "u", "ü", "e", "a",
        "imiz", "ımız", "umuz", "ümüz", "iniz", "ınız", "unuz", "ünüz", "miz", "mız", "muz", "müz",
        "ler", "lar", "leri", "ları", "lerin", "ların", "lerim", "larım",
        "ye", "ya", "yi", "yı", "yu", "yü", "nin", "nın", "nun", "nün", "le", "la", "yle", "yla",
        "den", "dan", "ten", "tan", "si", "sı", "su", "sü",
    ]

    /// Soyulan ekler, uzundan kısaya (aynı adımda en uzun eşleşen denenir, sonra kısaları da aday olur).
    static let suffixes: [String] = {
        let verbal = [
            "iyorum", "ıyorum", "uyorum", "üyorum", "iyorsun", "ıyorsun", "uyorsun", "üyorsun", "iyor", "ıyor", "uyor", "üyor",
            "yorum", "yor", "acağım", "eceğim", "acak", "ecek", "mak", "mek", "dım", "dim", "dum", "düm", "tım", "tim",
            "tum", "tüm", "dın", "din", "dun", "dün", "tın", "tin", "tun", "tün", "dı", "di", "du", "dü", "tı", "ti", "tu",
            "tü", "sın", "sin", "sun", "sün", "ır", "ir", "ur", "ür", "ar", "er", "ma", "me", "de", "da", "te", "ta",
        ]
        return Array(Set(verbal).union(nominalSuffixes)).sorted { $0.count > $1.count }
    }()

    /// Ünsüz yumuşamasının tersi: kök sonundaki b/c/d/ğ → p/ç/t/k.
    static let hardening: [Character: Character] = ["b": "p", "c": "ç", "d": "t", "ğ": "k"]

    static func turkishStems(_ word: String) -> [String] {
        var results: [String] = []
        var frontier: [String] = [word]
        for _ in 0..<3 {
            var next: [String] = []
            for form in frontier {
                for suffix in suffixes where form.hasSuffix(suffix) && form.count > suffix.count {
                    var stem = String(form.dropLast(suffix.count))
                    if stem.count <= 2, !nominalSuffixes.contains(suffix) || ["de", "da", "te", "ta"].contains(suffix) { continue }
                    if stem.count >= 2, stem.hasSuffix("y"), "aeıioöuü".contains(stem.dropLast().last ?? "x") {
                        results.append(String(stem.dropLast()))           // kaynaştırma: suyu → su
                    }
                    if let last = stem.last, let hard = hardening[last] {
                        results.append(String(stem.dropLast()) + String(hard))
                    }
                    results.append(stem)
                    next.append(stem)
                    stem = ""
                }
            }
            frontier = next
            if frontier.isEmpty { break }
        }
        return unique(results)
    }

    static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
