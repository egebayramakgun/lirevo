// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Uzaktan kapatma anahtarı dosyası `capabilities.json` (docs/backend_schema.md §8.2).
///
/// Bu tip yalnızca biçimi tanımlar. Dosyanın indirilmesi, ETag, Ed25519 imza doğrulaması ve
/// "son geçerli kopya" saklama `CapabilitiesService` içinde yapılır (M8-T3).
///
/// İleri uyumluluk: bilinmeyen anahtarlar ve bilinmeyen özellik adları yok sayılır.
public struct RemoteCapabilities: Sendable, Equatable, Decodable {
    /// Bu sürümün anladığı en yüksek şema. Daha yüksek şemalı dosyalar uygulanmaz.
    public static let supportedSchema = 1

    public struct FeatureRule: Sendable, Equatable, Decodable {
        public var enabled: Bool
        public var blockedOSBuilds: [String]
        public var blockedAppVersions: [String]

        public init(enabled: Bool = true, blockedOSBuilds: [String] = [], blockedAppVersions: [String] = []) {
            self.enabled = enabled
            self.blockedOSBuilds = blockedOSBuilds
            self.blockedAppVersions = blockedAppVersions
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            blockedOSBuilds = try container.decodeIfPresent([String].self, forKey: .blockedOSBuilds) ?? []
            blockedAppVersions = try container.decodeIfPresent([String].self, forKey: .blockedAppVersions) ?? []
        }

        /// Bu kural verilen ortamda özelliğe izin veriyor mu?
        public func isAllowed(osBuild: String, appVersion: String) -> Bool {
            enabled && !blockedOSBuilds.contains(osBuild) && !blockedAppVersions.contains(appVersion)
        }

        private enum CodingKeys: String, CodingKey {
            case enabled, blockedOSBuilds, blockedAppVersions
        }
    }

    public var schema: Int
    public var issuedAt: Date?
    /// Biçimde tanımlı, henüz uygulanmıyor: anlamı M8-T3'te netleşecek
    /// (docs/backend_schema.md §8.2 açık not).
    public var minAppVersion: String?
    public var features: [String: FeatureRule]
    /// Doluysa menüde tek seferlik gösterilir (M8-T3).
    public var message: String?

    public init(
        schema: Int = RemoteCapabilities.supportedSchema,
        issuedAt: Date? = nil,
        minAppVersion: String? = nil,
        features: [String: FeatureRule] = [:],
        message: String? = nil
    ) {
        self.schema = schema
        self.issuedAt = issuedAt
        self.minAppVersion = minAppVersion
        self.features = features
        self.message = message
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        issuedAt = try container.decodeIfPresent(Date.self, forKey: .issuedAt)
        minAppVersion = try container.decodeIfPresent(String.self, forKey: .minAppVersion)
        features = try container.decodeIfPresent([String: FeatureRule].self, forKey: .features) ?? [:]
        message = try container.decodeIfPresent(String.self, forKey: .message)
    }

    public static func decode(from data: Data) throws -> RemoteCapabilities {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RemoteCapabilities.self, from: data)
    }

    private enum CodingKeys: String, CodingKey {
        case schema, issuedAt, minAppVersion, features, message
    }
}

/// Çalışan sistem hakkında bilgiler.
public enum SystemInfo {
    /// macOS build numarası (ör. `25B78`). Okunamazsa boş dizgi.
    public static var osBuild: String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
