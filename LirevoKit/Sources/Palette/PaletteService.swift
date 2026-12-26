// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import CryptoKit
import Foundation
import os
import Persistence

/// Palet servisine verilen kapak (NowPlaying'den bağımsız; dönüşüm uygulama katmanında).
public enum ArtworkInput: Sendable, Equatable {
    case data(Data)
    case url(URL)

    /// Önbellek anahtarı: veri için `sha1(bayt)`, URL için URL'nin kendisi (docs/backend_schema.md §2).
    public var cacheKey: String {
        switch self {
        case let .data(data): "sha1:" + Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
        case let .url(url): url.absoluteString
        }
    }
}

/// Kapaktan palet üretir, önbellekler ve `PaletteReady` yayınlar (docs/trd.md §4.3, docs/app_flow.md §3).
///
/// - Önce `palette_cache`; yoksa kapak (veri ya da HTTPS URL) çözülür, çıkarılır ve önbelleğe yazılır.
/// - Kapak yoksa ya da çözülemezse yeni palet yayınlanmaz: son palet kalır (docs/app_flow.md §13).
/// - Art arda gelen isteklerde yalnız sonuncusu yayınlanır.
public actor PaletteService: HealthReporting {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public nonisolated let id = SubsystemID.palette
    public static let maxDownloadBytes = 10 * 1024 * 1024

    private let database: AppDatabase?
    private let eventBus: EventBus
    private let fetch: Fetch
    private let logger = Log.logger(.palette)
    private var currentHealth: HealthState = .ok
    private var generation = 0
    private var saturationBoost: Double = 0
    /// Elle renkler (sahnedeki `color.mode = manual`, M7-T3): varken albüm paleti yerine bu yayınlanır.
    private var manual: ResolvedPalette?
    private var lastExtracted: (trackID: String?, palette: ExtractedPalette)?

    public init(database: AppDatabase?, eventBus: EventBus, userAgent: String) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        let session = URLSession(configuration: configuration)
        self.init(database: database, eventBus: eventBus) { url in
            if FaultInjection.isActive(.noNetwork) { throw URLError(.notConnectedToInternet) }
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    public init(database: AppDatabase?, eventBus: EventBus, fetch: @escaping Fetch) {
        self.database = database
        self.eventBus = eventBus
        self.fetch = fetch
    }

    public var health: HealthState { currentHealth }

    /// Yeni parça veya kapak. `artwork` `nil` ise hiçbir şey yayınlanmaz (son palet kalır).
    public func update(trackID: String, artwork: ArtworkInput?) async {
        generation += 1
        let ticket = generation
        guard let artwork else { return }
        do {
            let extracted = try await palette(for: artwork)
            guard ticket == generation else { return }   // daha yeni bir istek geldi
            lastExtracted = (trackID, extracted)
            setHealth(.ok)
            eventBus.publish(PaletteReady(
                trackID: trackID, palette: manual ?? PaletteMapper.resolve(extracted, saturationBoost: saturationBoost), extracted: extracted))
        } catch {
            guard ticket == generation else { return }
            logger.error("Palet üretilemedi: \(String(describing: error), privacy: .public)")
            setHealth(.degraded(reason: "artwork"))
        }
    }

    /// Sahnenin `saturationBoost` ayarı değişti: son palet yeniden eşlenip yayınlanır.
    public func setSaturationBoost(_ value: Double) {
        guard value != saturationBoost else { return }
        saturationBoost = value
        republish()
    }

    /// Elle renkler; `nil` albüm renklerine döner. Değişince son palet hemen yeniden yayınlanır.
    public func setManual(_ palette: ResolvedPalette?) {
        guard palette != manual else { return }
        manual = palette
        republish()
    }

    private func republish() {
        if let manual {
            eventBus.publish(PaletteReady(trackID: lastExtracted?.trackID, palette: manual, extracted: lastExtracted?.palette))
            return
        }
        guard let last = lastExtracted else { return }
        eventBus.publish(PaletteReady(
            trackID: last.trackID, palette: PaletteMapper.resolve(last.palette, saturationBoost: saturationBoost), extracted: last.palette))
    }

    func palette(for artwork: ArtworkInput) async throws -> ExtractedPalette {
        let key = artwork.cacheKey
        if let database, let record = try? await database.cachedPalette(artworkKey: key),
           let primary = OKLab(storageString: record.primary), let highlight = OKLab(storageString: record.highlight),
           let secondary = OKLab(storageString: record.secondary) {
            return ExtractedPalette(primary: primary, highlight: highlight, secondary: secondary, isMonochrome: record.isMonochrome)
        }
        let data: Data
        switch artwork {
        case let .data(bytes):
            data = bytes
        case let .url(url):
            guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
            data = try await fetch(url)
            guard data.count <= Self.maxDownloadBytes else { throw URLError(.dataLengthExceedsMaximum) }
        }
        let extracted = try await Task.detached(priority: .utility) { try PaletteExtractor.extract(imageData: data) }.value
        if let database {
            // Önbellek yazılamazsa palet yine kullanılır (veritabanı sağlığı ayrıca raporlanır).
            try? await database.storePalette(PaletteCacheRecord(
                artworkKey: key, primary: extracted.primary.storageString, highlight: extracted.highlight.storageString,
                secondary: extracted.secondary.storageString, isMonochrome: extracted.isMonochrome))
        }
        return extracted
    }

    private func setHealth(_ state: HealthState) {
        guard state != currentHealth else { return }
        currentHealth = state
        eventBus.publish(HealthChanged(subsystem: id, state: state))
    }
}
