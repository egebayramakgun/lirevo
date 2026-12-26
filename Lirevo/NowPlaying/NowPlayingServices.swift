// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Lyrics
import NowPlaying
import Palette
import Persistence

/// Çalma izleme servislerinin sahibi: kaynaklar, saat ve hakem (docs/trd.md §4.1).
///
/// Başlatmak izin istemi **açmaz**: kaynaklar script göndermeden önce Otomasyon iznini istem açmadan
/// sorgular. İstem yalnız `requestAccess(for:)` ile, kullanıcı eylemiyle açılır (docs/app_flow.md §2).
final class NowPlayingServices {
    let clock: PlaybackClock
    let arbiter: SourceArbiter
    let sources: [any NowPlayingSource]
    let palette: PaletteService
    let lyrics: LyricsService

    private let eventBus: EventBus
    private var activityTask: Task<Void, Never>?
    private var paletteTasks: [Task<Void, Never>] = []
    private var activity: (any NSObjectProtocol)?

    /// - Parameter sources: Testler için sahte kaynaklar; `nil` ise gerçek Spotify ve Müzik kaynakları.
    init(appInfo: AppInfo, eventBus: EventBus, database: AppDatabase, sources: [any NowPlayingSource]? = nil,
         lyricsProviders: [any LyricsProvider]? = nil, flags: LiveFlags = LiveFlags()) {
        self.eventBus = eventBus
        clock = PlaybackClock(eventBus: eventBus)
        self.sources = sources ?? [
            PolledPlayerSource.spotify(eventBus: eventBus),
            PolledPlayerSource.music(eventBus: eventBus, userAgent: appInfo.userAgent),
        ]
        arbiter = SourceArbiter(
            sources: self.sources, clock: clock, eventBus: eventBus,
            offsetStore: DatabaseTrackOffsetStore(database: database))
        palette = PaletteService(database: database, eventBus: eventBus, userAgent: appInfo.userAgent)
        // Söz zinciri (docs/trd.md §4.2): yerel dosya → önbellek → LRCLIB (bayrak açıksa).
        let providers: [any LyricsProvider] = [
            LocalFileProvider(folders: { LocalLyricsFolders.existing(in: .standard) }),
            GatedLyricsProvider(LRCLIBProvider(userAgent: appInfo.userAgent, eventBus: eventBus)) { flags[.lrclibProvider] },
        ]
        lyrics = LyricsService(chain: LyricsChain(providers: lyricsProviders ?? providers, cache: CacheProvider(database: database)),
                               eventBus: eventBus)
    }

    func start() {
        guard activityTask == nil else { return }
        let arbiter = arbiter
        Task { await arbiter.start() }
        // Çalarken App Nap'i engelle: penceresiz menü çubuğu uygulamasında zamanlayıcılar ve Apple Event'ler
        // kısılır (docs/spikes/S4.md). Çalma durunca bırakılır.
        // Parça ve kapak değişimi → palet (Palette modülü NowPlaying'i bilmez; köprü burada).
        let tracks = eventBus.subscribe(to: TrackChanged.self)
        let artworks = eventBus.subscribe(to: ArtworkChanged.self)
        let palette = palette
        let lyrics = lyrics
        let lyricTracks = eventBus.subscribe(to: TrackChanged.self)
        paletteTasks = [
            Task { for await event in tracks { await palette.update(trackID: event.track.id, artwork: event.track.artwork.map(Self.input)) } },
            Task { for await event in lyricTracks { await lyrics.update(Self.query(event.track)) } },
            Task { for await event in artworks { await palette.update(trackID: event.track.id, artwork: event.track.artwork.map(Self.input)) } },
        ]
        let changes = eventBus.subscribe(to: PlaybackChanged.self)
        activityTask = Task { [weak self] in
            for await change in changes {
                self?.setKeepsActive(change.sample.state == .playing)
            }
        }
    }

    func stop() async {
        activityTask?.cancel()
        activityTask = nil
        paletteTasks.forEach { $0.cancel() }
        paletteTasks = []
        setKeepsActive(false)
        await arbiter.stop()
    }

    private func setKeepsActive(_ active: Bool) {
        if active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Playback sync")
        } else if !active, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
        }
    }

    nonisolated static func query(_ track: Track) -> TrackQuery {
        TrackQuery(title: track.title, artist: track.artist, album: track.album, duration: track.duration, source: track.source.rawValue)
    }

    nonisolated static func input(_ artwork: ArtworkRef) -> ArtworkInput {
        switch artwork {
        case let .data(data): .data(data)
        case let .url(url): .url(url)
        }
    }

    // MARK: Otomasyon izni

    /// Sistem Durumu satırı bir oynatıcıya aitse o oynatıcı.
    static func player(for subsystem: SubsystemID) -> PlayerSource? {
        PlayerSource.allCases.first { $0.subsystem == subsystem }
    }

    /// Kullanıcı "İzin ver" dedi: oynatıcı çalışıyorsa sistem izin istemi açılır.
    @discardableResult
    func requestAccess(for player: PlayerSource) async -> AutomationStatus {
        guard let source = sources.first(where: { $0.player == player }) as? PolledPlayerSource else { return .unknown(0) }
        return await source.requestAccess()
    }

    /// Sistem Ayarları > Gizlilik ve Güvenlik > Otomasyon.
    func openAutomationSettings() {
        NSWorkspace.shared.open(AutomationPermission.settingsURL)
    }
}

/// `TrackOffsetStore`'un veritabanı uyarlaması. Hatalar yutulur: düzeltme kaydedilemezse çalma etkilenmez
/// (docs/app_flow.md §13; veritabanı sağlığı ayrıca raporlanır).
nonisolated struct DatabaseTrackOffsetStore: TrackOffsetStore {
    let database: AppDatabase

    private func record(_ track: Track) -> TrackRecord {
        TrackRecord(
            id: track.id, source: track.source.rawValue, sourceTrackID: track.sourceTrackID, title: track.title,
            artist: track.artist, album: track.album, durationMs: Int((track.duration * 1000).rounded()))
    }

    func trackPlayed(_ track: Track) async {
        try? await database.recordTrackPlayed(record(track))
    }

    func offset(for track: Track) async -> TimeInterval? {
        guard let ms = try? await database.trackOffset(trackID: track.id) else { return nil }
        return Double(ms) / 1000
    }

    func setOffset(_ offset: TimeInterval, for track: Track) async {
        // Parça satırı yoksa (ör. veritabanı geçici olarak yazılamadı) önce onu yaz.
        try? await database.recordTrackPlayed(record(track))
        _ = try? await database.setTrackOffset(Int((offset * 1000).rounded()), trackID: track.id)
    }
}
