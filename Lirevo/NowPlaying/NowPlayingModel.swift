// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Observation
import os
import Palette
import SwiftUI

/// Menü panelindeki "Şimdi çalıyor" bölümünün görünüm modeli (docs/ui_ux_brief.md §4).
/// EventBus olaylarını dinler; komutları ve senkron düzeltmesini `SourceArbiter`'a iletir.
@MainActor
@Observable
final class NowPlayingModel {
    struct Item: Equatable {
        var title: String
        var artist: String
        var source: PlayerSource
        var trackID: String
    }

    private(set) var item: Item?
    private(set) var state: PlaybackState = .stopped
    private(set) var artwork: NSImage?
    private(set) var palette: ResolvedPalette?
    private(set) var userOffset: TimeInterval = 0
    private(set) var pinned: PlayerSource?
    /// Son komut başarısız olduysa (ör. izin yok) kısa süre gösterilir.
    private(set) var commandFailed = false

    @ObservationIgnored private let arbiter: SourceArbiter
    @ObservationIgnored private let clock: PlaybackClock
    @ObservationIgnored private let eventBus: EventBus
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// Son `TrackOffsetChanged`. Olay parça değişiminden önce de gelebilir (ayrı akışlar), bu yüzden parça kimliğiyle
    /// saklanır ve yeni parça gelince eşleşirse uygulanır.
    @ObservationIgnored private var lastOffset: TrackOffsetChanged?
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artworkRef: ArtworkRef?
    @ObservationIgnored private let fetchImage: @Sendable (URL) async -> Data?
    @ObservationIgnored private let logger = Log.logger(.nowPlaying)

    /// `source.pinned` (docs/backend_schema.md §3).
    static let pinnedKey = "source.pinned"

    init(
        arbiter: SourceArbiter, clock: PlaybackClock, eventBus: EventBus, defaults: UserDefaults = .standard,
        fetchImage: @escaping @Sendable (URL) async -> Data? = NowPlayingModel.download
    ) {
        self.arbiter = arbiter
        self.clock = clock
        self.eventBus = eventBus
        self.defaults = defaults
        self.fetchImage = fetchImage
        pinned = defaults.string(forKey: Self.pinnedKey).flatMap(PlayerSource.init(rawValue:))
    }

    /// Kayıtlı sabitlemeyi hakeme uygular ve olayları dinlemeye başlar.
    func start() {
        guard tasks.isEmpty else { return }
        let arbiter = arbiter, pinned = pinned
        Task { await arbiter.setPinned(pinned) }
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let artworkChanges = eventBus.subscribe(to: ArtworkChanged.self)
        let palettes = eventBus.subscribe(to: PaletteReady.self)
        let offsets = eventBus.subscribe(to: TrackOffsetChanged.self)
        tasks = [
            Task { [weak self] in for await event in offsets { self?.apply(event) } },
            Task { [weak self] in for await event in playback { self?.apply(event) } },
            Task { [weak self] in for await event in artworkChanges { self?.updateArtwork(event.track.artwork) } },
            Task { [weak self] in for await event in palettes { self?.apply(event) } },
        ]
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        artworkTask?.cancel()
    }

    // MARK: Olaylar

    func apply(_ event: PlaybackChanged) {
        state = event.sample.state
        guard let track = event.track else {
            item = nil
            updateArtwork(nil)
            palette = nil
            return
        }
        let new = Item(title: track.title, artist: track.artist, source: track.source, trackID: track.id)
        if new != item {
            if new.trackID != item?.trackID { palette = nil }
            item = new
            userOffset = lastOffset?.trackID == new.trackID ? lastOffset?.offset ?? 0 : 0
        }
        updateArtwork(track.artwork)
    }

    func apply(_ event: PaletteReady) {
        guard event.trackID == nil || event.trackID == item?.trackID else { return }
        palette = event.palette
    }

    private func updateArtwork(_ ref: ArtworkRef?) {
        guard ref != artworkRef else { return }
        artworkRef = ref
        artworkTask?.cancel()
        switch ref {
        case nil:
            artwork = nil
        case let .data(data):
            artwork = NSImage(data: data)
        case let .url(url):
            artwork = nil
            let fetch = fetchImage
            artworkTask = Task { [weak self] in
                let data = await fetch(url)
                guard !Task.isCancelled, let data else { return }
                self?.setArtwork(NSImage(data: data), for: ref)
            }
        }
    }

    private func setArtwork(_ image: NSImage?, for ref: ArtworkRef?) {
        guard ref == artworkRef else { return }
        artwork = image
    }

    /// Hakem düzeltmeyi yeni parçada sıfırlar, kayıtlı değeri eşzamansız yükler ya da kullanıcı ayarını uygular.
    func apply(_ event: TrackOffsetChanged) {
        lastOffset = event
        if event.trackID == item?.trackID { userOffset = event.offset }
    }

    func refreshOffset() { userOffset = clock.userOffset }

    /// Çalan parçanın ilerlemesi 0…1 (cam kart, M7-T1). Süre bilinmiyorsa 0.
    func progress() -> Double {
        let reading = clock.reading()
        guard let duration = reading.track?.duration, duration > 0 else { return 0 }
        return min(max(reading.position / duration, 0), 1)
    }

    // MARK: Kullanıcı eylemleri

    func send(_ command: PlaybackCommand) {
        let arbiter = arbiter
        Task { [weak self] in
            do {
                try await arbiter.send(command)
                self?.commandFailed = false
            } catch {
                self?.logger.info("Komut başarısız: \(String(describing: error), privacy: .public)")
                self?.commandFailed = true
            }
        }
    }

    /// Senkron kaydırıcısı (±2 sn, 0,1 sn adım).
    func setUserOffset(_ value: TimeInterval) {
        let rounded = (value * 10).rounded() / 10
        userOffset = min(max(rounded, -PlaybackClock.maxUserOffset), PlaybackClock.maxUserOffset)
        let arbiter = arbiter, target = userOffset
        Task { await arbiter.setUserOffset(target) }
    }

    func setPinned(_ player: PlayerSource?) {
        pinned = player
        if let player { defaults.set(player.rawValue, forKey: Self.pinnedKey) } else { defaults.removeObject(forKey: Self.pinnedKey) }
        let arbiter = arbiter
        Task { await arbiter.setPinned(player) }
    }

    /// "+0.3" biçimi (birim metni görünümde, yerelleştirilmiş).
    static func formattedOffset(_ value: TimeInterval) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == 0 ? "0.0" : String(format: "%+.1f", rounded)
    }

    /// Kapak indirme: yalnız HTTPS, en fazla 10 MB.
    nonisolated static func download(_ url: URL) async -> Data? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.httpAdditionalHeaders = ["User-Agent": AppInfo.current.userAgent]
        guard let (data, response) = try? await URLSession(configuration: configuration).data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 10 * 1024 * 1024 else { return nil }
        return data
    }
}

extension OKLab {
    var color: Color {
        let c = sRGB
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: 1)
    }
}
