// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

/// Parça kimliği ve eşleştirme normalizasyonu (docs/trd.md §4.2, docs/backend_schema.md §2).
///
/// Kimlik süreden bağımsızdır: `sha1(norm_artist|norm_title)`. Aynı şarkının remaster, canlı veya
/// "feat." ekli adları aynı kimliğe düşer; versiyonlar süreyle (±2 sn) ayrılır.
public enum TrackIdentity {
    /// Başlıktan temizlenen ekler (M5-T2). Yalnız **aynı kaydı** gösteren süsler silinir: remaster, radyo/tekli/albüm
    /// sürümü, mono/stereo, explicit/clean, bonus/deluxe, canlı, film/dizi kaynağı, konuk sanatçı, yapımcı. Farklı
    /// kayıt olan sürümler (remix, akustik, enstrümantal, "Taylor's Version") korunur; aynı adlı versiyonları süre
    /// (±2 sn) ayırır. Sıra önemlidir: önce parantezli ekler, sonra " - …" kuyrukları.
    private static let titlePatterns: [String] = [
        // (feat. X), [ft. X], (with X), (featuring X), (prod. X), tam genişlikli parantezler dahil
        #"\s*[\(\[（]\s*(feat\.?|ft\.?|featuring|with|prod\.?|produced by)\s[^\)\]）]*[\)\]）]"#,
        // (Remastered 2011), [Live], (Radio Edit), (Single Version), (Mono), (Bonus Track), (Live at …), (Explicit)
        #"\s*[\(\[（][^\)\]）]*\b(remaster(ed)?|radio edit|single version|album version|mono|stereo|live|bonus track|deluxe|explicit|clean|clean version)\b[^\)\]）]*[\)\]）]"#,
        // (From "Frozen"), [from the series Arcane League of Legends]
        #"\s*[\(\[（]\s*from\s[^\)\]）]*[\)\]）]"#,
        // " - Remastered 2011", " - Radio Edit", " - Live", " - 2011 Remaster", " - Single Version"
        #"\s+[-–—]\s+[^-–—]*\b(remaster(ed)?|radio edit|single version|album version|mono|stereo|live|explicit|bonus track)\b.*$"#,
        // " - From "Movie"", " - From the Netflix Series …"
        #"\s+[-–—]\s+from\s.+$"#,
        // sonda kalan "feat. X", "prod. X"
        #"\s+(feat\.?|ft\.?|featuring|prod\.?)\s.+$"#,
    ]

    /// İlk sanatçıyı ayıran ayraçlar. Grup adlarındaki "&" / "," (ör. "Simon & Garfunkel") da bölünür: kimlik için
    /// tutarlılık yeter (Spotify "A, B", Müzik "A & B" verir); arama puanlaması tam adı da dener (`artistVariants`).
    private static let artistSeparators = [
        " feat. ", " feat ", " ft. ", " ft ", " featuring ", " & ", ", ", " x ", " × ", " with ", " vs. ", " vs ",
        "; ", "、", " / ",
    ]

    /// Başlığın eklerden arındırılmış hâli (özgün yazım ve büyük/küçük harf korunur).
    public static func cleanedTitle(_ title: String) -> String {
        var out = title
        for pattern in titlePatterns {
            out = out.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        // Her şey silindiyse (ör. başlığın kendisi "Live") özgün başlık kalır.
        return trimmed.isEmpty ? title.trimmingCharacters(in: .whitespaces) : trimmed
    }

    /// İlk sanatçı (`&`, `,`, `feat` vb. ayrımından önceki kısım).
    public static func primaryArtist(_ artist: String) -> String {
        var out = artist
        for separator in artistSeparators {
            if let range = out.range(of: separator, options: .caseInsensitive) { out = String(out[..<range.lowerBound]) }
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? artist.trimmingCharacters(in: .whitespaces) : trimmed
    }

    /// Arama puanlaması için başlık biçimleri (docs/trd.md §4.2): temizlenmiş başlık, parantez dışı ve parantez içi
    /// kısım (ör. `Through the Night (밤편지)` → `Through the Night`, `밤편지`). Tekrarsız, boş anahtarsız, sıra korunur.
    public static func titleVariants(_ title: String) -> [String] {
        variants(cleanedTitle(title))
    }

    /// Arama puanlaması için sanatçı biçimleri: tam ad, ilk sanatçı ve parantez dışı/içi kısımlar
    /// (ör. `IU (아이유)` → `IU`, `아이유`; `Jesse & Joy` → tam ad ve `Jesse`).
    public static func artistVariants(_ artist: String) -> [String] {
        let full = artist.trimmingCharacters(in: .whitespaces)
        return unique([full] + variants(full) + variants(primaryArtist(full)))
    }

    private static func variants(_ text: String) -> [String] {
        var out = [text]
        if let open = text.firstIndex(where: { "([（".contains($0) }),
           let close = text[open...].firstIndex(where: { ")]）".contains($0) }) {
            let outside = (String(text[..<open]) + String(text[text.index(after: close)...])).trimmingCharacters(in: .whitespaces)
            let inside = text[text.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            out += [outside, inside]
        }
        return unique(out)
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !key($0).isEmpty && seen.insert(key($0)).inserted }
    }

    /// Karşılaştırma anahtarı: küçük harf, aksan ve genişlik duyarsız, yalnız harf ve rakam.
    public static func key(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.filter { $0.isLetter || $0.isNumber })
    }

    public static func normalizedTitle(_ title: String) -> String { key(cleanedTitle(title)) }
    public static func normalizedArtist(_ artist: String) -> String { key(primaryArtist(artist)) }

    /// `sha1(norm_artist|norm_title)`, küçük harf onaltılık (40 karakter).
    public static func trackID(artist: String, title: String) -> String {
        let input = normalizedArtist(artist) + "|" + normalizedTitle(title)
        return Insecure.SHA1.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
