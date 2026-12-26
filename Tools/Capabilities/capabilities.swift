// SPDX-License-Identifier: GPL-3.0-or-later
//
// capabilities.json imzalama aracı (M8-T3, docs/backend_schema.md §8.2).
//
//   swift -suppress-warnings Tools/Capabilities/capabilities.swift keygen          Anahtar çifti üretir; gizli anahtar giriş Keychain'ine yazılır,
//                                                               yalnız AÇIK anahtar yazdırılır. Var olan anahtarın üstüne yazmaz.
//   swift -suppress-warnings Tools/Capabilities/capabilities.swift public          Açık anahtarı yazdırır.
//   swift -suppress-warnings Tools/Capabilities/capabilities.swift sign <dosya>    Dosyayı denetler, imzalar, <dosya>.sig yazar.
//   swift -suppress-warnings Tools/Capabilities/capabilities.swift verify <dosya> <açık anahtar>
//   swift -suppress-warnings Tools/Capabilities/capabilities.swift selftest        Keychain'e dokunmadan imza/doğrulama denemesi.
//
// Gizli anahtar hiçbir zaman ekrana, dosyaya ya da depoya yazılmaz. Her kullanımda macOS onay ister.

import CryptoKit
import Foundation
import Security

let service = "lirevo-capabilities-signing"
let account = "ed25519"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Hata: \(message)\n".utf8))
    exit(1)
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
    else { fail("Keychain'de anahtar okunamadı (\(status)). Önce `keygen` çalıştır.") }
    return key
}

func keygen() {
    // Veri istenmez: yalnız var mı diye bakılır (onay penceresi açılmaz).
    let existing: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecReturnAttributes as String: true]
    let found = SecItemCopyMatching(existing as CFDictionary, nil)
    guard found == errSecItemNotFound else { fail("Anahtar zaten var (\(found)); üstüne yazılmaz. Açık anahtar için `public`.") }
    let key = Curve25519.Signing.PrivateKey()
    // Boş güvenilir uygulama listesi: anahtarı okuyan her program için macOS onay ister.
    var access: SecAccess?
    guard SecAccessCreate("Lirevo capabilities signing key" as CFString, [] as CFArray, &access) == errSecSuccess, let access
    else { fail("erişim denetimi oluşturulamadı") }
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                               kSecAttrAccount as String: account, kSecAttrLabel as String: "Lirevo capabilities signing key",
                               kSecAttrAccess as String: access, kSecValueData as String: key.rawRepresentation]
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { fail("Keychain'e yazılamadı (\(status))") }
    print("Açık anahtar (Config/App.xcconfig → APP_CAPABILITIES_PUBLIC_KEY):")
    print(key.publicKey.rawRepresentation.base64EncodedString())
}

/// Uygulamanın reddedeceği ya da yanlış anlayacağı dosyayı imzalamaz.
func validate(_ data: Data, now: Date = Date()) -> String? {
    let known: Set<String> = ["lockScreenBridge", "lrclibProvider", "translation", "clipExport", "symbolMapperML"]
    guard data.count <= 64 * 1024 else { return "dosya 64 KB'tan büyük" }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "geçerli JSON değil" }
    guard root["schema"] as? Int == 1 else { return "schema 1 olmalı" }
    guard let text = root["issuedAt"] as? String, let issued = ISO8601DateFormatter().date(from: text)
    else { return "issuedAt eksik ya da biçimi yanlış (ör. 2026-12-26T12:00:00Z)" }
    guard issued <= now.addingTimeInterval(300) else { return "issuedAt gelecekte: sonraki dosyalar \"eski\" sayılıp reddedilir" }
    guard let features = root["features"] as? [String: [String: Any]] else { return "features eksik" }
    if let unknown = features.keys.first(where: { !known.contains($0) }) { return "bilinmeyen özellik: \(unknown)" }
    for (name, rule) in features {
        for (key, value) in rule {
            switch key {
            case "enabled": guard value is Bool else { return "\(name).enabled true/false olmalı" }
            case "blockedOSBuilds", "blockedAppVersions": guard value is [String] else { return "\(name).\(key) metin listesi olmalı" }
            default: return "\(name) içinde bilinmeyen alan: \(key)"
            }
        }
    }
    return nil
}

func read(_ path: String) -> Data {
    guard let data = FileManager.default.contents(atPath: path) else { fail("okunamadı: \(path)") }
    return data
}

func isValid(_ data: Data, signature: Data, publicKey: String) -> Bool {
    guard let raw = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
          let bytes = Data(base64Encoded: publicKey), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes)
    else { return false }
    return key.isValidSignature(raw, for: data)
}

func encodedSignature(_ data: Data, _ key: Curve25519.Signing.PrivateKey) -> Data {
    guard let signature = try? key.signature(for: data) else { fail("imzalanamadı") }
    return Data((signature.base64EncodedString() + "\n").utf8)
}

func selftest() {
    let key = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey()
    func json(_ issued: String, _ features: String) -> Data { Data(#"{"schema":1,"issuedAt":"\#(issued)","features":\#(features)}"#.utf8) }
    let good = json("2026-01-01T00:00:00Z", #"{"lockScreenBridge":{"enabled":false,"blockedOSBuilds":["X"]}}"#)
    let signature = encodedSignature(good, key)
    let checks: [(String, Bool)] = [
        ("geçerli dosya", validate(good) == nil),
        ("imza doğru", isValid(good, signature: signature, publicKey: key.publicKey.rawRepresentation.base64EncodedString())),
        ("başka anahtar", !isValid(good, signature: signature, publicKey: other.publicKey.rawRepresentation.base64EncodedString())),
        ("değişmiş içerik", !isValid(good + Data(" ".utf8), signature: signature, publicKey: key.publicKey.rawRepresentation.base64EncodedString())),
        ("gelecek tarih", validate(json("2999-01-01T00:00:00Z", "{}")) != nil),
        ("yazım hatası", validate(json("2026-01-01T00:00:00Z", #"{"lockscreen":{"enabled":false}}"#)) != nil),
        ("yanlış alan", validate(json("2026-01-01T00:00:00Z", #"{"lockScreenBridge":{"enable":false}}"#)) != nil),
        ("tarihsiz", validate(Data(#"{"schema":1,"features":{}}"#.utf8)) != nil),
    ]
    for (name, ok) in checks { print("\(ok ? "✓" : "✗") \(name)") }
    exit(checks.allSatisfy(\.1) ? 0 : 1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch (arguments.first, arguments.count) {
case ("keygen", 1): keygen()
case ("public", 1): print(loadKey().publicKey.rawRepresentation.base64EncodedString())
case ("sign", 2):
    let data = read(arguments[1])
    if let problem = validate(data) { fail(problem) }
    let output = arguments[1] + ".sig"
    guard FileManager.default.createFile(atPath: output, contents: encodedSignature(data, loadKey())) else { fail("yazılamadı: \(output)") }
    print("İmzalandı: \(output)")
case ("verify", 3):
    let ok = isValid(read(arguments[1]), signature: read(arguments[1] + ".sig"), publicKey: arguments[2])
    print(ok ? "İmza geçerli" : "İmza GEÇERSİZ")
    exit(ok ? 0 : 1)
case ("selftest", 1): selftest()
default: fail("kullanım: keygen | public | sign <dosya> | verify <dosya> <açık anahtar> | selftest")
}
