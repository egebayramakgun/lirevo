// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

/// Parça kimliği ve eşleştirme normalizasyonu (docs/trd.md §4.2, docs/backend_schema.md §2).
///
/// Kimlik süreden bağımsızdır: `sha1(norm_artist|norm_title)`. Aynı şarkının remaster, canlı veya
/// "feat." ekli adları aynı kimliğe düşer; versiyonlar süreyle (±2 sn) ayrılır.
public enum TrackIdentity {
    /// Başlıktan temizlenen ekler. Sıra önemlidir: önce parantezli ekler, sonra " - …" kuyrukları.
    private static let titlePatterns: [String] = [
        // (feat. X), [ft. X], (with X), (featuring X)
        #"\s*[\(\[]\s*(feat\.?|ft\.?|featuring|with)\s[^\)\]]*[\)\]]"#,
        // (Remastered 2011), [Live], (Radio Edit), (Single Version), (Mono), (Bonus Track), (Live at …)
        #"\s*[\(\[][^\)\]]*\b(remaster(ed)?|radio edit|single version|album version|mono|stereo|live|bonus track|deluxe)\b[^\)\]]*[\)\]]"#,
        // " - Remastered 2011", " - Radio Edit", " - Live", " - 2011 Remaster", " - Single Version"
        #"\s+[-–—]\s+[^-–—]*\b(remaster(ed)?|radio edit|single version|album version|mono|stereo|live|version|edit)\b.*$"#,
        // sonda kalan "feat. X"
        #"\s+(feat\.?|ft\.?|featuring)\s.+$"#,
    ]

    private static let artistSeparators = [" feat. ", " feat ", " ft. ", " featuring ", " & ", ", ", " x ", " X ", " with ", "、", " / "]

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
