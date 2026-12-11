// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import NowPlaying

private let origin: UInt64 = 50_000_000_000
private func host(_ seconds: TimeInterval) -> UInt64 { HostTime.adding(seconds, to: origin) }

private let spotifySong = Track(source: .spotify, sourceTrackID: "spotify:track:s1", title: "Spotify Song", artist: "S", duration: 200)
private let spotifySong2 = Track(source: .spotify, sourceTrackID: "spotify:track:s2", title: "Other Song", artist: "S", duration: 180)
private let musicSong = Track(source: .music, sourceTrackID: "M1", title: "Music Song", artist: "M", duration: 240)

private func snap(_ track: Track?, _ state: PlaybackState, _ position: TimeInterval, at time: TimeInterval) -> SourceUpdate {
    .snapshot(PlayerSnapshot(track: track, sample: PlaybackSample(position: position, machTime: host(time), state: state)))
}

/// Yalnız komutları kaydeden kaynak; güncellemeler testte `handle` ile verilir.
private actor StubSource: NowPlayingSource {
    nonisolated let player: PlayerSource
    nonisolated let id: SubsystemID
    var commands: [PlaybackCommand] = []
    var refreshes = 0
    init(_ player: PlayerSource) { self.player = player; id = player.subsystem }
    var health: HealthState { .ok }
    func start() async {}
    func stop() async {}
    func updates() async -> AsyncStream<SourceUpdate> { AsyncStream { _ in } }
    func refresh() async { refreshes += 1 }
    func send(_ command: PlaybackCommand) async throws { commands.append(command) }
}

private actor MemoryOffsetStore: TrackOffsetStore {
    var offsets: [String: TimeInterval] = [:]
    var played: [String] = []
    func trackPlayed(_ track: Track) async { played.append(track.id) }
    func offset(for track: Track) async -> TimeInterval? { offsets[track.id] }
    func setOffset(_ offset: TimeInterval, for track: Track) async { offsets[track.id] = offset }
    func seed(_ offset: TimeInterval, for track: Track) { offsets[track.id] = offset }
}

/// Olayları toplar; `finish()` otobüsü kapatıp o ana kadarki tüm olayları sırayla döndürür.
private struct Recorder {
    let bus = EventBus()
    let playback: AsyncStream<PlaybackChanged>
    let tracks: AsyncStream<TrackChanged>
    let artwork: AsyncStream<ArtworkChanged>
    let offsets: AsyncStream<TrackOffsetChanged>

    init() {
        playback = bus.subscribe(to: PlaybackChanged.self)
        tracks = bus.subscribe(to: TrackChanged.self)
        artwork = bus.subscribe(to: ArtworkChanged.self)
        offsets = bus.subscribe(to: TrackOffsetChanged.self)
    }

    func finish() async -> (playback: [PlaybackChanged], tracks: [Track], artwork: [Track], offsets: [TrackOffsetChanged]) {
        bus.finishAll()
        var p: [PlaybackChanged] = [], t: [Track] = [], a: [Track] = [], o: [TrackOffsetChanged] = []
        for await event in playback { p.append(event) }
        for await event in tracks { t.append(event.track) }
        for await event in artwork { a.append(event.track) }
        for await event in offsets { o.append(event) }
        return (p, t, a, o)
    }
}

private func makeArbiter(_ recorder: Recorder, clock: PlaybackClock = PlaybackClock(), pinned: PlayerSource? = nil,
                         store: (any TrackOffsetStore)? = nil) -> (SourceArbiter, StubSource, StubSource) {
    let spotify = StubSource(.spotify), music = StubSource(.music)
    let arbiter = SourceArbiter(sources: [spotify, music], clock: clock, eventBus: recorder.bus, pinned: pinned,
                                offsetStore: store, now: { host(999) })
    return (arbiter, spotify, music)
}

@Suite struct SourceArbiterTests {
    @Test func singleSourcePublishesOnlyMeaningfulChanges() async {
        let recorder = Recorder()
        let clock = PlaybackClock()
        let (arbiter, _, _) = makeArbiter(recorder, clock: clock)

        await arbiter.handle(snap(spotifySong, .playing, 0, at: 0), from: .spotify)
        await arbiter.handle(snap(spotifySong, .playing, 1.01, at: 1), from: .spotify)   // sıradan örnek
        await arbiter.handle(snap(spotifySong, .playing, 2.0, at: 2), from: .spotify)
        await arbiter.handle(snap(spotifySong, .paused, 2.5, at: 2.5), from: .spotify)
        await arbiter.handle(snap(spotifySong, .playing, 2.5, at: 10), from: .spotify)
        await arbiter.handle(snap(spotifySong, .playing, 90, at: 11), from: .spotify)    // seek

        let events = await recorder.finish()
        #expect(events.tracks == [spotifySong])
        #expect(events.playback.map(\.sample.state) == [.playing, .paused, .playing, .playing])
        #expect(events.playback.last?.sample.position == 90)
        #expect(abs(clock.position(at: host(12)) - 91) < 1e-6)
        let state = await arbiter.state
        #expect(state.active == .spotify && state.track == spotifySong && state.playback == .playing)
        #expect(state.available == [.spotify])
    }

    @Test func mostRecentlyStartedPlayerBecomesActive() async {
        let recorder = Recorder()
        let (arbiter, _, _) = makeArbiter(recorder)

        await arbiter.handle(snap(spotifySong, .playing, 0, at: 0), from: .spotify)
        #expect(await arbiter.state.active == .spotify)
        // Müzik de çalmaya başladı: en son durum değiştiren o.
        await arbiter.handle(snap(musicSong, .playing, 0, at: 5), from: .music)
        #expect(await arbiter.state.active == .music)
        // Arka plandaki Spotify'ın sıradan örnekleri aktifliği değiştirmez.
        await arbiter.handle(snap(spotifySong, .playing, 6, at: 6), from: .spotify)
        #expect(await arbiter.state.active == .music)
        // Spotify'da parça değişti (anlamlı değişiklik) → aktif Spotify.
        await arbiter.handle(snap(spotifySong2, .playing, 0, at: 7), from: .spotify)
        #expect(await arbiter.state.active == .spotify)

        let events = await recorder.finish()
        #expect(events.tracks == [spotifySong, musicSong, spotifySong2])
        #expect(events.playback.map(\.track) == [spotifySong, musicSong, spotifySong2])
    }

    @Test func pausedPlayerNeverStealsFromPlayingOne() async {
        let recorder = Recorder()
        let (arbiter, _, _) = makeArbiter(recorder)
        await arbiter.handle(snap(musicSong, .paused, 30, at: 0), from: .music)
        await arbiter.handle(snap(spotifySong, .playing, 0, at: 1), from: .spotify)
        // Müzik'te duraklatılmışken parça değişti: en son değişiklik onda ama çalmıyor.
        await arbiter.handle(snap(Track(source: .music, sourceTrackID: "M2", title: "X", artist: "M", duration: 100), .paused, 0, at: 2), from: .music)
        #expect(await arbiter.state.active == .spotify)
        _ = await recorder.finish()
    }

    @Test func activeIsKeptWhenNothingPlaysThenFollowsWhoResumes() async {
        let recorder = Recorder()
        let (arbiter, _, _) = makeArbiter(recorder)
        await arbiter.handle(snap(spotifySong, .playing, 0, at: 0), from: .spotify)
        await arbiter.handle(snap(musicSong, .playing, 0, at: 1), from: .music)
        await arbiter.handle(snap(spotifySong, .paused, 2, at: 2), from: .spotify)
        #expect(await arbiter.state.active == .music)
        await arbiter.handle(snap(musicSong, .paused, 3, at: 4), from: .music)
        // İkisi de duraklatıldı: aktif (Müzik) korunur.
        #expect(await arbiter.state.active == .music)
        #expect(await arbiter.state.playback == .paused)
        await arbiter.handle(snap(spotifySong, .playing, 2, at: 9), from: .spotify)
        #expect(await arbiter.state.active == .spotify)
        _ = await recorder.finish()
    }

    @Test func fallsBackWhenActivePlayerQuits() async {
        let recorder = Recorder()
        let clock = PlaybackClock()
        let (arbiter, _, _) = makeArbiter(recorder, clock: clock)
        await arbiter.handle(snap(spotifySong, .paused, 50, at: 0), from: .spotify)
        await arbiter.handle(snap(musicSong, .playing, 0, at: 1), from: .music)
        await arbiter.handle(.unavailable, from: .music)
        // Müzik kapandı: parçası duran Spotify'a düşer.
        var state = await arbiter.state
        #expect(state.active == .spotify && state.track == spotifySong && state.playback == .paused)
        await arbiter.handle(.unavailable, from: .spotify)
        state = await arbiter.state
        #expect(state.active == nil && state.track == nil && state.playback == .stopped && state.available.isEmpty)
        #expect(clock.reading(at: host(5)).track == nil)

        let events = await recorder.finish()
        #expect(events.playback.last == PlaybackChanged(sample: PlaybackSample(position: 0, machTime: host(999), state: .stopped), track: nil))
        #expect(events.tracks == [spotifySong, musicSong, spotifySong])
    }

    @Test func pinnedSourceWinsEvenWhenOtherPlays() async {
        let recorder = Recorder()
        let (arbiter, _, _) = makeArbiter(recorder, pinned: .spotify)
        await arbiter.handle(snap(musicSong, .playing, 0, at: 0), from: .music)
        // Sabitlenen Spotify kapalı: parça gösterilmez.
        var state = await arbiter.state
        #expect(state.active == .spotify && state.track == nil && state.pinned == .spotify)
        await arbiter.handle(snap(spotifySong, .paused, 10, at: 1), from: .spotify)
        state = await arbiter.state
        #expect(state.active == .spotify && state.track == spotifySong)

        // Sabitleme kalkınca çalan Müzik aktif olur; Müzik'e sabitlenince orada kalır.
        await arbiter.setPinned(nil)
        #expect(await arbiter.state.active == .music)
        await arbiter.setPinned(.music)
        await arbiter.handle(snap(spotifySong, .playing, 10, at: 2), from: .spotify)
        #expect(await arbiter.state.active == .music)

        let events = await recorder.finish()
        #expect(events.tracks == [spotifySong, musicSong])
    }

    @Test func artworkArrivalPublishesArtworkChangedOnly() async {
        let recorder = Recorder()
        let (arbiter, _, _) = makeArbiter(recorder)
        let cover = ArtworkRef.url(URL(string: "https://is1-ssl.mzstatic.com/a/600x600bb.jpg")!)
        await arbiter.handle(snap(musicSong, .playing, 0, at: 0), from: .music)
        await arbiter.handle(snap(musicSong.withArtwork(cover), .playing, 0, at: 0), from: .music)
        await arbiter.handle(snap(musicSong.withArtwork(cover), .playing, 1, at: 1), from: .music)

        let events = await recorder.finish()
        #expect(events.tracks == [musicSong])
        #expect(events.artwork == [musicSong.withArtwork(cover)])
        #expect(events.playback.count == 1)
        #expect(await arbiter.state.track?.artwork == cover)
    }

    @Test func stoppedPlayerWithoutTrackShowsNothing() async {
        let recorder = Recorder()
        let (arbiter, _, _) = makeArbiter(recorder)
        await arbiter.handle(snap(spotifySong, .playing, 0, at: 0), from: .spotify)
        await arbiter.handle(snap(nil, .stopped, 0, at: 1), from: .spotify)
        let state = await arbiter.state
        #expect(state.track == nil && state.playback == .stopped)
        #expect(state.available == [.spotify])   // oynatıcı açık ama parça yok
        let events = await recorder.finish()
        #expect(events.playback.map(\.sample.state) == [.playing, .stopped])
    }

    @Test func storedOffsetIsLoadedPerTrackAndNudgesArePersisted() async throws {
        let recorder = Recorder()
        let clock = PlaybackClock()
        let store = MemoryOffsetStore()
        await store.seed(-0.3, for: spotifySong)
        let (arbiter, _, _) = makeArbiter(recorder, clock: clock, store: store)

        await arbiter.handle(snap(spotifySong, .playing, 0, at: 0), from: .spotify)
        try await waitUntil { clock.userOffset == -0.3 }
        #expect(await store.played == [spotifySong.id])

        // Kısayol adımı: saate uygulanır ve parçaya kaydedilir.
        let nudged = await arbiter.nudgeUserOffset(by: 0.1)
        #expect(abs(nudged + 0.2) < 1e-9)
        #expect(abs((await store.offsets[spotifySong.id] ?? 0) + 0.2) < 1e-9)

        // Yeni parçada düzeltme sıfırlanır (kayıt yok).
        await arbiter.handle(snap(spotifySong2, .playing, 0, at: 5), from: .spotify)
        #expect(clock.userOffset == 0)
        try await waitUntil { await store.played.count == 2 }
        #expect(clock.userOffset == 0)

        // Eski parçaya dönünce kayıtlı değer geri gelir.
        await arbiter.handle(snap(spotifySong, .playing, 0, at: 9), from: .spotify)
        try await waitUntil { abs(clock.userOffset + 0.2) < 1e-9 }

        // Her değişim menüye olarak yayınlanır: sıfırlama, kayıtlı değer, kullanıcı adımı.
        let offsets = await recorder.finish().offsets.map { "\($0.trackID == spotifySong.id ? "s1" : "s2") \(($0.offset * 10).rounded() / 10)" }
        #expect(offsets == ["s1 0.0", "s1 -0.3", "s1 -0.2", "s2 0.0", "s1 0.0", "s1 -0.2"])
    }

    @Test func commandsGoToActiveSource() async throws {
        let recorder = Recorder()
        let (arbiter, spotify, music) = makeArbiter(recorder)
        await #expect(throws: NowPlayingError.playerNotRunning) { try await arbiter.send(.playPause) }

        await arbiter.handle(snap(spotifySong, .playing, 0, at: 0), from: .spotify)
        await arbiter.handle(snap(musicSong, .playing, 0, at: 1), from: .music)
        try await arbiter.send(.next)
        await arbiter.refresh()
        #expect(await music.commands == [.next])
        #expect(await music.refreshes == 1)
        #expect(await spotify.commands.isEmpty)
        _ = await recorder.finish()
    }

    @Test func worksEndToEndWithMockSources() async throws {
        let recorder = Recorder()
        let clock = PlaybackClock()
        let spotify = MockSource(player: .spotify, timeline: MockTimeline([.init(at: 0, .play(spotifySong)), .init(at: 20, .pause)]), origin: origin)
        let music = MockSource(player: .music, timeline: MockTimeline([.init(at: 10, .play(musicSong)), .init(at: 30, .quit)]), origin: origin)
        let arbiter = SourceArbiter(sources: [spotify, music], clock: clock, eventBus: recorder.bus)
        await arbiter.start()

        await spotify.advance(to: 5)
        try await waitUntil { await arbiter.state.active == .spotify }
        await music.advance(to: 15)
        try await waitUntil { await arbiter.state.active == .music }
        #expect(abs(clock.position(at: host(15)) - 5) < 1e-6)
        await spotify.advance(to: 25)
        await music.advance(to: 35)
        try await waitUntil { await arbiter.state.active == .spotify }
        #expect(await arbiter.state.playback == .paused)
        await arbiter.stop()

        let events = await recorder.finish()
        #expect(events.tracks == [spotifySong, musicSong, spotifySong])
    }
}

/// Koşul sağlanana kadar kısa aralıklarla bekler (en fazla ~2 sn).
private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
    for _ in 0..<400 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("koşul zamanında sağlanmadı")
}
