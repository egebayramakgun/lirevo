// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import CryptoKit
import Foundation
import os

/// Uzak kapatma dosyası geçerli bir içerikle güncellendi (docs/backend_schema.md §6).
public struct CapabilitiesUpdated: BusEvent, Equatable {
    public var flags: FeatureFlags
    /// Menüde tek seferlik gösterilecek mesaj; yoksa `nil`.
    public var message: String?

    public init(flags: FeatureFlags, message: String?) {
        self.flags = flags
        self.message = message
    }
}

/// `capabilities.json`'ın adresi ve doğrulama anahtarı (`Config/App.xcconfig` → Info.plist).
public struct CapabilitiesConfiguration: Sendable, Equatable {
    public static let urlInfoKey = "AppCapabilitiesURL"
    public static let publicKeyInfoKey = "AppCapabilitiesPublicKey"

    public var url: URL
    /// Ed25519 açık anahtarı (32 bayt).
    public var publicKey: Data

    public init(url: URL, publicKey: Data) {
        self.url = url
        self.publicKey = publicKey
    }

    /// Adres ya da anahtar eksik veya geçersizse `nil`: servis kapalı kalır, istek yapılmaz.
    public init?(infoDictionary info: [String: Any]) {
        guard let raw = info[Self.urlInfoKey] as? String, let url = URL(string: raw), url.scheme == "https", url.host() != nil,
              let text = info[Self.publicKeyInfoKey] as? String, let key = Data(base64Encoded: text), key.count == 32
        else { return nil }
        self.init(url: url, publicKey: key)
    }

    /// İmza dosyası: aynı adres + `.sig`.
    var signatureURL: URL { url.appendingPathExtension("sig") }
}

/// Uzaktan kapatma anahtarı (M8-T3, docs/trd.md §4.11, docs/backend_schema.md §8.2).
///
/// - Günde bir indirir (ETag ile). İmza (Ed25519, dosyanın ham baytları üzerinde) geçerli değilse dosya reddedilir;
///   **son geçerli kopya** geçerli kalır. O da yoksa yerel varsayılanlar.
/// - Diskteki kopya her okunuşta yeniden doğrulanır.
/// - Geri sarma koruması: `issuedAt` eldeki kopyadan eski olan (ya da hiç olmayan) dosya, imzası geçerli olsa da reddedilir;
///   eski bir dosyayı yeniden sunmak kapatılmış bir özelliği geri açamaz.
/// - Yalnız kapatır: kural `FeatureFlags.applying`'de.
public actor CapabilitiesService: HealthReporting {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public enum HealthReason {
        public static let invalidSignature = "capabilities: invalid signature"
        public static let invalidContent = "capabilities: invalid content"
        public static let outdated = "capabilities: older than the current copy"
    }

    enum Rejection: Error, Equatable {
        case signature, content, outdated
    }

    public static let checkInterval: TimeInterval = 24 * 60 * 60
    /// Başarısız denemeden sonra (ağ yok, geçersiz dosya).
    static let retryInterval: TimeInterval = 60 * 60
    static let maxSize = 64 * 1024
    static let lastSuccessKey = "capabilities.lastSuccess"
    static let etagKey = "capabilities.etag"

    public nonisolated let id = SubsystemID.capabilities
    public private(set) var health: HealthState

    private let configuration: CapabilitiesConfiguration?
    private let directory: URL
    private let flags: LiveFlags
    private let base: FeatureFlags
    private let osBuild: String
    private let appVersion: String
    private let defaults: UserDefaults
    private let eventBus: EventBus?
    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private var current: RemoteCapabilities?
    private var loop: Task<Void, Never>?
    private let logger = Log.logger(.capabilities)

    /// Son geçerli kopya kurulurken eşzamanlı uygulanır: kapatılmış bir özellik açılışta bir an bile çalışmaz.
    public init(configuration: CapabilitiesConfiguration?, directory: URL, flags: LiveFlags, osBuild: String = SystemInfo.osBuild,
                appVersion: String, defaults: UserDefaults = .standard, eventBus: EventBus? = nil,
                fetch: @escaping Fetch, now: @escaping @Sendable () -> Date = { Date() }) {
        self.configuration = configuration
        self.directory = directory
        self.flags = flags
        base = flags.current
        self.osBuild = osBuild
        self.appVersion = appVersion
        self.defaults = defaults
        self.eventBus = eventBus
        self.fetch = fetch
        self.now = now
        health = configuration == nil ? .disabled : .ok
        if let configuration, let stored = Self.loadStored(directory, publicKey: configuration.publicKey) {
            current = stored
            flags.set(base.applying(stored, osBuild: osBuild, appVersion: appVersion))
        }
    }

    /// Saklı kopyanın mesajı ve bayrakları (açılışta menü için).
    public var state: CapabilitiesUpdated {
        CapabilitiesUpdated(flags: flags.current, message: Self.displayMessage(current?.message))
    }

    public func start() {
        guard configuration != nil, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.checkIfDue() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Süresi geldiyse kontrol eder; bir sonraki kontrole kadar beklenecek süre (en çok bir saat: uyku ve saat değişimi).
    func checkIfDue() async -> TimeInterval {
        let last = defaults.object(forKey: Self.lastSuccessKey) as? Date
        // Gelecekteki kayıt (saat geri alınmış) "süresi gelmiş" sayılır.
        let elapsed = last.map { now().timeIntervalSince($0) } ?? .infinity
        if elapsed >= 0, elapsed < Self.checkInterval {
            return min(Self.checkInterval - elapsed, Self.retryInterval)
        }
        await check()
        return Self.retryInterval
    }

    /// Dosyayı şimdi indirip doğrular ve uygular.
    public func check() async {
        guard let configuration else { return }
        var request = URLRequest(url: configuration.url)
        if current != nil, let etag = defaults.string(forKey: Self.etagKey) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await fetch(request)
            if response.statusCode == 304, current != nil { return succeeded() }
            guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
            let (signature, signatureResponse) = try await fetch(URLRequest(url: configuration.signatureURL))
            guard signatureResponse.statusCode == 200 else { throw URLError(.badServerResponse) }
            let remote = try Self.verify(data, signature: signature, publicKey: configuration.publicKey)
            if let known = current?.issuedAt, (remote.issuedAt ?? .distantPast) < known { throw Rejection.outdated }
            store(data, signature: signature)
            defaults.set(response.value(forHTTPHeaderField: "ETag"), forKey: Self.etagKey)
            current = remote
            flags.set(base.applying(remote, osBuild: osBuild, appVersion: appVersion))
            succeeded()
            eventBus?.publish(state)
            logger.info("capabilities.json uygulandı")
        } catch let rejection as Rejection {
            logger.error("capabilities.json reddedildi: \(String(describing: rejection), privacy: .public)")
            let reason = switch rejection {
            case .signature: HealthReason.invalidSignature
            case .content: HealthReason.invalidContent
            case .outdated: HealthReason.outdated
            }
            setHealth(.degraded(reason: reason))
        } catch {
            // Ağ yok ya da sunucu yanıt vermiyor: son geçerli kopya sürer; kullanıcı için sorun değil.
            logger.info("capabilities.json alınamadı: \((error as NSError).code, privacy: .public)")
        }
    }

    private func succeeded() {
        defaults.set(now(), forKey: Self.lastSuccessKey)
        setHealth(.ok)
    }

    private func setHealth(_ state: HealthState) {
        guard state != health else { return }
        health = state
        eventBus?.publish(HealthChanged(subsystem: id, state: state))
    }

    // MARK: Doğrulama ve saklama

    /// İmzayı ham baytlar üzerinde doğrular, sonra çözümler. İmza dosyası: 64 baytlık imzanın Base64 metni.
    static func verify(_ data: Data, signature: Data, publicKey: Data) throws -> RemoteCapabilities {
        guard data.count <= maxSize, signature.count <= 1024,
              let raw = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(raw, for: data)
        else { throw Rejection.signature }
        guard let remote = try? RemoteCapabilities.decode(from: data), remote.schema <= RemoteCapabilities.supportedSchema
        else { throw Rejection.content }
        return remote
    }

    private static func files(_ directory: URL) -> (json: URL, signature: URL) {
        (directory.appending(path: "capabilities.json"), directory.appending(path: "capabilities.json.sig"))
    }

    static func loadStored(_ directory: URL, publicKey: Data) -> RemoteCapabilities? {
        let files = files(directory)
        guard let data = try? Data(contentsOf: files.json), let signature = try? Data(contentsOf: files.signature) else { return nil }
        return try? verify(data, signature: signature, publicKey: publicKey)
    }

    private func store(_ data: Data, signature: Data) {
        let files = Self.files(directory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: files.json, options: .atomic)
            try signature.write(to: files.signature, options: .atomic)
        } catch {
            logger.error("capabilities.json saklanamadı: \((error as NSError).code, privacy: .public)")
        }
    }

    /// Boş mesaj yok sayılır; menüyü taşırmasın diye kısaltılır.
    static func displayMessage(_ message: String?) -> String? {
        guard let text = message?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return String(text.prefix(300))
    }

    /// Çerezsiz, önbelleksiz `URLSession`; kişisel veri göndermez.
    public static func session(userAgent: String) -> Fetch {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        return { request in
            guard request.url?.scheme == "https" else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
            if FaultInjection.isActive(.noNetwork) { throw URLError(.notConnectedToInternet) }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }
}
