// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// Söz araması için parça bilgisi (docs/trd.md §4.2).
public struct TrackQuery: Sendable, Equatable {
    /// `TrackIdentity.trackID` (süreden bağımsız).
    public var trackID: String
    public var title: String
    public var artist: String
    public var album: String?
    /// Saniye; bilinmiyorsa 0.
    public var duration: TimeInterval
    /// Oynatıcı kaynağı (`track.source`), önbellek parça satırı için.
    public var source: String

    public init(title: String, artist: String, album: String? = nil, duration: TimeInterval, source: String) {
        self.trackID = TrackIdentity.trackID(artist: artist, title: title)
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.source = source
    }
}

/// Bir sağlayıcının bulduğu söz: ham metin (önbelleğe yazılır) ve ayrıştırılmış hâli.
public struct LyricsResult: Sendable, Equatable {
    public var provider: ProviderID
    /// Sağlayıcıdaki kayıt kimliği (ör. LRCLIB id).
    public var providerRef: String?
    public var raw: String
    public var parsed: ParsedLyrics
    public var language: String?
    public var isInstrumental: Bool
    /// Sözün ait olduğu kaydın süresi (sn); bilinmiyorsa `nil`.
    public var duration: TimeInterval?

    public init(provider: ProviderID, providerRef: String? = nil, raw: String, parsed: ParsedLyrics, language: String? = nil,
                isInstrumental: Bool = false, duration: TimeInterval? = nil) {
        self.provider = provider
        self.providerRef = providerRef
        self.raw = raw
        self.parsed = parsed
        self.language = language ?? parsed.metadata["language"]
        self.isInstrumental = isInstrumental
        self.duration = duration
    }

    /// Enstrümantal parça ya da zamanlı satırlar: söz katmanı için yeterli.
    public var isUsable: Bool { isInstrumental || parsed.isSynced }
}

/// Sağlayıcı hatası. Hata, zinciri durdurmaz; ama hata olan bir aramada negatif önbelleğe yazılmaz
/// (docs/app_flow.md §5: ağ yoksa bağlantı gelince yeniden denenir).
public enum LyricsProviderError: Error, Equatable, Sendable {
    /// Bağlantı yok, zaman aşımı, DNS.
    case network
    /// 429: sağlayıcı bir süre `degraded`.
    case rateLimited
    /// 5xx ya da beklenmeyen yanıt.
    case server(Int)

    /// `URLError`'ı sınıflar; diğer hatalar `server(0)`.
    public static func from(_ error: any Error) -> LyricsProviderError {
        if let error = error as? LyricsProviderError { return error }
        if error is URLError { return .network }
        return .server(0)
    }
}

/// Söz kaynağı (docs/trd.md §4.2). Ticari sağlayıcı uygulanmaz; protokol genişletmeye açıktır.
public protocol LyricsProvider: Sendable {
    var id: ProviderID { get }
    /// Küçük olan önce denenir.
    var priority: Int { get }
    /// `nil`: bu kaynakta yok (kesin). Hata: denenemedi (ağ, sunucu); `LyricsProviderError` önerilir.
    func fetch(_ query: TrackQuery) async throws -> LyricsResult?
    /// `true`: önbellekten **önce** sorulur ve sonucu önbelleğe yazılmaz (yerel dosyalar: eklenen dosya hemen geçerli).
    var skipsCache: Bool { get }
}

extension LyricsProvider {
    public var skipsCache: Bool { false }
}

/// HTTP GET soyutlaması: testlerde sahte yanıt verilir. Yalnız HTTPS.
public typealias HTTPFetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum HTTP {
    /// `URLSession` ile GET. `User-Agent` her istekte (`AppInfo.userAgent`); çerez ve önbellek yok.
    public static func session(userAgent: String, timeout: TimeInterval = 4) -> HTTPFetch {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        configuration.httpShouldSetCookies = false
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
