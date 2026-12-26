// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// iTunes Search API ile kapak araması (docs/backend_schema.md §7.2). Yalnız Müzik kapak verisi
/// vermediğinde kullanılır. Gönderilen veri: sanatçı ve parça adı (kişisel veri değil), isteğe bağlı ülke kodu.
///
/// Yanlış kapak göstermemek için sonuç ancak normalize sanatçı **ve** başlık eşleşiyorsa, süre biliniyorsa
/// ±3 sn içindeyse kabul edilir.
public struct ITunesArtworkLookup: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    private let fetch: Fetch
    private let country: String?

    /// - Parameters:
    ///   - userAgent: `AppInfo.userAgent`.
    ///   - country: İki harfli mağaza kodu (ör. "tr"); önce bu mağazada, sonuç yoksa varsayılan mağazada aranır.
    public init(userAgent: String, country: String? = Locale.current.region?.identifier.lowercased(), timeout: TimeInterval = 4) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        let session = URLSession(configuration: configuration)
        self.init(country: country) { url in
            if FaultInjection.isActive(.noNetwork) { throw URLError(.notConnectedToInternet) }
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    public init(country: String?, fetch: @escaping Fetch) {
        self.country = country
        self.fetch = fetch
    }

    public func artworkURL(artist: String, title: String, duration: TimeInterval) async -> URL? {
        // Önce kullanıcının mağazası, sonuç yoksa varsayılan mağaza (bazı mağazalar boş döner, docs/spikes/S3.md).
        let stores: [String?] = country == nil ? [nil] : [country, nil]
        for store in stores {
            guard let url = Self.searchURL(artist: artist, title: title, country: store),
                  let data = try? await fetch(url),
                  let match = Self.bestMatch(in: data, artist: artist, title: title, duration: duration) else { continue }
            return match
        }
        return nil
    }

    static func searchURL(artist: String, title: String, country: String?) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: "\(TrackIdentity.primaryArtist(artist)) \(TrackIdentity.cleanedTitle(title))"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "5"),
        ] + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
        return components?.url
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            var trackName: String?
            var artistName: String?
            var trackTimeMillis: Double?
            var artworkUrl100: String?
        }
        var results: [Item]
    }

    static func bestMatch(in data: Data, artist: String, title: String, duration: TimeInterval) -> URL? {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let wantedTitle = TrackIdentity.normalizedTitle(title), wantedArtist = TrackIdentity.normalizedArtist(artist)
        guard !wantedTitle.isEmpty, !wantedArtist.isEmpty else { return nil }
        for item in response.results {
            guard TrackIdentity.normalizedTitle(item.trackName ?? "") == wantedTitle,
                  TrackIdentity.normalizedArtist(item.artistName ?? "") == wantedArtist else { continue }
            if duration > 0, let millis = item.trackTimeMillis, abs(millis / 1000 - duration) > 3 { continue }
            if let url = enlarged(item.artworkUrl100) { return url }
        }
        return nil
    }

    /// `…/100x100bb.jpg` → `…/600x600bb.jpg`; yalnız HTTPS ve Apple'ın görsel alan adı.
    static func enlarged(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text.replacingOccurrences(of: "100x100", with: "600x600")),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") else { return nil }
        return url
    }
}
