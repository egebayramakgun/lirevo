// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Lirevo

/// M7-T8 kabul ölçütü: eksik anahtar yok. Kaynak katalogları okunur: çevrilecek her anahtarın Türkçesi var, boş değil,
/// biçim belirteçleri (%@, %lld…) İngilizceyle aynı. Ayrıca derlenen uygulamada Türkçe dosyalar var.
struct CatalogCompletenessTests {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Lirevo")

    static func catalog(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appending(path: name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Bir yerelleştirmenin değer(ler)i: `stringUnit`, `stringSet` ya da çoğul `variations`.
    static func values(_ localization: [String: Any]?) -> [String] {
        guard let localization else { return [] }
        if let unit = localization["stringUnit"] as? [String: Any], let value = unit["value"] as? String { return [value] }
        if let set = localization["stringSet"] as? [String: Any], let values = set["values"] as? [String] { return values }
        if let variations = localization["variations"] as? [String: Any] {
            return variations.values.flatMap { ($0 as? [String: Any])?.values.compactMap { values($0 as? [String: Any]) }.flatMap { $0 } ?? [] }
        }
        return []
    }

    static func specifiers(_ s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "%(?:\\d+\\$)?(?:lld|ld|d|@|f|\\.\\d+f)")
        return regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }.sorted()
    }

    @Test(arguments: ["Localizable.xcstrings", "InfoPlist.xcstrings", "AppShortcuts.xcstrings"])
    func everyKeyHasTurkish(_ file: String) throws {
        let strings = try #require(try Self.catalog(file)["strings"] as? [String: [String: Any]])
        var missing: [String] = [], mismatched: [String] = []
        for (key, entry) in strings {
            if entry["shouldTranslate"] as? Bool == false { continue }
            let localizations = entry["localizations"] as? [String: Any]
            let tr = Self.values(localizations?["tr"] as? [String: Any])
            if tr.isEmpty || tr.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { missing.append(key); continue }
            let en = Self.values(localizations?["en"] as? [String: Any]).first ?? key
            if Self.specifiers(en) != Self.specifiers(tr[0]) { mismatched.append(key) }
        }
        #expect(missing.isEmpty, "\(file): Türkçesi eksik: \(missing.sorted())")
        #expect(mismatched.isEmpty, "\(file): biçim belirteçleri uyuşmuyor: \(mismatched.sorted())")
    }

    /// Derlenen uygulama: Türkçe dosyalar pakette; paket görünümlerinin metinleri (ör. cam kart) uygulama kataloğundan çözülüyor.
    @Test func bundleHasTurkish() throws {
        let path = try #require(Bundle.main.path(forResource: "tr", ofType: "lproj"))
        let tr = try #require(Bundle(path: path))
        #expect(tr.localizedString(forKey: "Previous", value: nil, table: nil) == "Önceki")
        #expect(tr.localizedString(forKey: "Settings…", value: nil, table: nil) == "Ayarlar…")
        #expect(tr.path(forResource: "AppShortcuts", ofType: "strings") != nil)
    }
}
