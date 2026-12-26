// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Testing
@testable import NowPlaying

/// Sahte sürücü: okuma sonuçları kuyruğa konur; yapılan çağrılar sayılır.
private final class FakeDriver: PlayerDriver, @unchecked Sendable {
    struct State {
        var running = true
        var playback: [Result<DriverPlayback, NowPlayingError>] = []
        var track: Result<Track?, NowPlayingError> = .success(nil)
        var commandError: NowPlayingError?
        var playbackReads = 0
        var trackReads = 0
        var commands: [PlaybackCommand] = []
        var artwork: ArtworkRef?
        var automation: AutomationStatus = .granted
        var automationAfterRequest: AutomationStatus?
        var automationChecks = 0
        var accessRequests = 0
        var artworkRequests = 0
        var continuation: AsyncStream<DriverEvent>.Continuation?
    }

    let player = PlayerSource.spotify
    let state = OSAllocatedUnfairLock(initialState: State())

    func isRunning() -> Bool { state.withLock { $0.running } }

    func automationStatus() -> AutomationStatus {
        state.withLock { s in
            s.automationChecks += 1
            return s.automation
        }
    }

    func requestAutomationAccess() async -> AutomationStatus {
        state.withLock { s in
            s.accessRequests += 1
            if let after = s.automationAfterRequest { s.automation = after }
            return s.automation
        }
    }

    func readPlayback() async throws -> DriverPlayback {
        try state.withLock { s in
            s.playbackReads += 1
            guard !s.playback.isEmpty else { throw NowPlayingError.scriptFailed(code: -1) }
            return try (s.playback.count > 1 ? s.playback.removeFirst() : s.playback[0]).get()
        }
    }

    func readTrack() async throws -> Track? {
        try state.withLock { s in
            s.trackReads += 1
            return try s.track.get()
        }
    }

    func perform(_ command: PlaybackCommand) async throws {
        try state.withLock { s in
            s.commands.append(command)
            if let error = s.commandError { throw error }
        }
    }

    func resolveArtwork(for track: Track) async -> ArtworkRef? {
        state.withLock { s in
            s.artworkRequests += 1
            return s.artwork
        }
    }

    func events() -> AsyncStream<DriverEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: DriverEvent.self)
        state.withLock { $0.continuation = continuation }
        return stream
    }

    func send(_ event: DriverEvent) { state.withLock { $0.continuation }?.yield(event) }
}

private let song = Track(
    source: .spotify, sourceTrackID: "spotify:track:a", title: "A", artist: "X", duration: 200,
    artwork: .url(URL(string: "https://i.scdn.co/image/abc")!))
private let other = Track(source: .spotify, sourceTrackID: "spotify:track:b", title: "B", artist: "X", duration: 100)

private func playing(_ position: TimeInterval, id: String? = "spotify:track:a", at time: UInt64 = 100) -> Result<DriverPlayback, NowPlayingError> {
    .success(DriverPlayback(state: .playing, position: position, sourceTrackID: id, machTime: time))
}

private final class ManualNow: Sendable {
    let value = OSAllocatedUnfairLock(initialState: UInt64(1_000_000))
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = HostTime.adding(seconds, to: $0) } }
}

private func makeSource(_ driver: FakeDriver, bus: EventBus? = nil, now: ManualNow = ManualNow()) -> PolledPlayerSource {
    PolledPlayerSource(driver: driver, eventBus: bus, now: { now.value.withLock { $0 } })
}

private func next(_ stream: AsyncStream<SourceUpdate>, _ count: Int) async -> [SourceUpdate] {
    var out: [SourceUpdate] = []
    for await update in stream {
        out.append(update)
        if out.count == count { break }
    }
    return out
}

@Suite struct PolledPlayerSourceTests {
    @Test func playingPollEmitsSnapshotAndUsesPlayingInterval() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(12.5)]; $0.track = .success(song) }
        let source = makeSource(driver)
        let stream = await source.updates()

        // Parça yeni görüldü: önce hızlı teyit okuması, sonra normal aralık.
        #expect(await source.poll() == 0.25)
        #expect(await source.poll() == 1)
        let updates = await next(stream, 1)
        #expect(updates == [.snapshot(PlayerSnapshot(track: song, sample: PlaybackSample(position: 12.5, machTime: 100, state: .playing)))])
        #expect(await source.health == .ok)
    }

    @Test func trackMetadataIsReadOnlyWhenTrackChanges() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1), playing(2), playing(0, id: "spotify:track:b"), playing(1, id: "spotify:track:b")]; $0.track = .success(song) }
        let source = makeSource(driver)
        _ = await source.poll()
        _ = await source.poll()
        #expect(driver.state.withLock { $0.trackReads } == 1)
        driver.state.withLock { $0.track = .success(other) }
        _ = await source.poll()
        _ = await source.poll()
        #expect(driver.state.withLock { $0.trackReads } == 2)
    }

    @Test func pausedAndStoppedUseIdleInterval() async {
        let driver = FakeDriver()
        driver.state.withLock {
            $0.playback = [
                .success(DriverPlayback(state: .paused, position: 30, sourceTrackID: "spotify:track:a", machTime: 5)),
                .success(DriverPlayback(state: .stopped, position: 0, sourceTrackID: nil, machTime: 6)),
            ]
            $0.track = .success(song)
        }
        let source = makeSource(driver)
        let stream = await source.updates()
        #expect(await source.poll() == 5)
        #expect(await source.poll() == 5)
        let updates = await next(stream, 2)
        #expect(updates[1] == .snapshot(PlayerSnapshot(track: nil, sample: PlaybackSample(position: 0, machTime: 6, state: .stopped))))
    }

    @Test func neverScriptsWhenPlayerIsNotRunning() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.running = false; $0.playback = [playing(1)] }
        let source = makeSource(driver)
        let stream = await source.updates()
        #expect(await source.poll() == nil)
        #expect(await source.poll() == nil)
        #expect(driver.state.withLock { $0.playbackReads } == 0)
        #expect(await next(stream, 1) == [.unavailable])
        #expect(await source.health == .ok)   // oynatıcının kapalı olması hata değil
        await #expect(throws: NowPlayingError.playerNotRunning) { try await source.send(.play) }
        #expect(driver.state.withLock { $0.commands }.isEmpty)
    }

    @Test func permissionDeniedStopsPollingAndReportsUnavailable() async {
        let bus = EventBus()
        let healthEvents = bus.subscribe(to: HealthChanged.self)
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [.failure(.permissionDenied)] }
        let source = makeSource(driver, bus: bus)
        let stream = await source.updates()

        // Yoklama durmaz: izin geri gelirse fark edilsin diye boş aralıkta yeniden kontrol edilir.
        #expect(await source.poll() == 5)
        #expect(await source.health == .unavailable(reason: PolledPlayerSource.HealthReason.automationDenied))
        #expect(await next(stream, 1) == [.unavailable])
        var iterator = healthEvents.makeAsyncIterator()
        #expect(await iterator.next() == HealthChanged(subsystem: .spotify, state: .unavailable(reason: "automationDenied")))
    }

    @Test func neverScriptsBeforePermissionIsDetermined() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.automation = .notDetermined; $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        let stream = await source.updates()

        #expect(await source.poll() == 5)
        #expect(await source.poll() == 5)
        // Script gönderilseydi sistem izin istemini açardı.
        #expect(driver.state.withLock { $0.playbackReads } == 0)
        #expect(await source.health == .unavailable(reason: PolledPlayerSource.HealthReason.automationRequired))
        #expect(await next(stream, 1) == [.unavailable])

        // Kullanıcı "İzin ver" dedi ve istemi onayladı.
        driver.state.withLock { $0.automationAfterRequest = .granted }
        #expect(await source.requestAccess() == .granted)
        #expect(driver.state.withLock { $0.accessRequests } == 1)
        #expect(await source.poll() == 0.25)
        #expect(await source.health == .ok)
    }

    @Test func deniedPermissionIsDetectedWithoutScripting() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.automation = .denied; $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        #expect(await source.poll() == 5)
        #expect(driver.state.withLock { $0.playbackReads } == 0)
        #expect(await source.health == .unavailable(reason: PolledPlayerSource.HealthReason.automationDenied))

        // Kullanıcı Sistem Ayarları'ndan izni açtı: bir sonraki kontrolde kendiliğinden toparlanır.
        driver.state.withLock { $0.automation = .granted }
        #expect(await source.poll() == 0.25)
        #expect(await source.health == .ok)
    }

    /// M8-T2 hata enjeksiyonu: `noAutomation` reddedilmiş izin gibi davranır (script gönderilmez), `scriptTimeout`
    /// AppleScript çağrısını zaman aşımına düşürür; ikisi de çökmeden geri çekilir.
    @Test func injectedFaults() async throws {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        await FaultInjection.$override.withValue([.noAutomation]) {
            let source = makeSource(driver)
            #expect(await source.poll() == 5)
            #expect(driver.state.withLock { $0.playbackReads } == 0)
            #expect(await source.health == .unavailable(reason: PolledPlayerSource.HealthReason.automationDenied))
        }
        await FaultInjection.$override.withValue([.scriptTimeout]) {
            await #expect(throws: NowPlayingError.timedOut) {
                try await AppleScriptRunner().run("return 1") { $0.int32Value }
            }
        }
    }

    @Test func unknownPermissionStatusNeverScriptsAndCountsAsFailure() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.automation = .unknown(-1712); $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        #expect(await source.poll() == 1)
        #expect(await source.poll() == 1)
        #expect(await source.poll() == 10)   // üçüncü hatada geri çekilme
        #expect(driver.state.withLock { $0.playbackReads } == 0)
        #expect(await source.health == .degraded(reason: PolledPlayerSource.HealthReason.timeouts))
    }

    @Test func permissionIsNotRecheckedOnceAccessIsConfirmed() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        _ = await source.poll()
        _ = await source.poll()
        _ = await source.poll()
        #expect(driver.state.withLock { $0.automationChecks } == 1)
    }

    @Test func requestAccessDoesNotLaunchClosedPlayer() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.running = false }
        let source = makeSource(driver)
        #expect(await source.requestAccess() == .targetNotRunning)
        #expect(driver.state.withLock { $0.accessRequests } == 0)
    }

    @Test func notificationContentIsIgnoredWithoutAccess() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [.failure(.permissionDenied)] }
        let source = makeSource(driver)
        let stream = await source.updates()
        _ = await source.poll()
        // İzin yokken gelen bildirim parça bilgisi taşısa da yayınlanmaz (kısmi mod yok).
        await source.handle(.changed(PlayerSnapshot(track: song, sample: PlaybackSample(position: 5, machTime: 9, state: .playing))))
        await source.stop()
        var all: [SourceUpdate] = []
        for await update in stream { all.append(update) }
        #expect(all == [.unavailable])
    }

    @Test func recoversWhenPermissionIsGranted() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [.failure(.permissionDenied), playing(3)]; $0.track = .success(song) }
        let source = makeSource(driver)
        _ = await source.poll()
        #expect(await source.poll() == 0.25)   // izin geldi, parça ilk kez okundu
        #expect(await source.health == .ok)
    }

    @Test func notificationWithAccessEmitsImmediatelyKeepingCachedArtwork() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        _ = await source.poll()
        let stream = await source.updates()

        // Bildirimdeki parça kapaksız; aynı kayıt olduğu için önbellekteki (kapaklı) korunur.
        let bare = Track(source: .spotify, sourceTrackID: "spotify:track:a", title: "A", artist: "X", duration: 200)
        await source.handle(.changed(PlayerSnapshot(track: bare, sample: PlaybackSample(position: 40, machTime: 50, state: .paused))))
        let updates = await next(stream, 2)
        #expect(updates[1] == .snapshot(PlayerSnapshot(track: song, sample: PlaybackSample(position: 40, machTime: 50, state: .paused))))
    }

    @Test func threeFailuresDegradeAndBackOffExponentially() async {
        let now = ManualNow()
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [.failure(.timedOut)] }
        let source = makeSource(driver, now: now)

        #expect(await source.poll() == 1)
        #expect(await source.poll() == 1)
        #expect(await source.health == .ok)
        #expect(await source.poll() == 10)
        #expect(await source.health == .degraded(reason: PolledPlayerSource.HealthReason.timeouts))

        // Geri çekilme sürerken script gönderilmez.
        let reads = driver.state.withLock { $0.playbackReads }
        now.advance(4)
        let remaining = await source.poll()
        #expect(abs((remaining ?? 0) - 6) < 0.001)
        #expect(driver.state.withLock { $0.playbackReads } == reads)

        // Süre dolunca yeniden dener; yine başarısızsa süre ikiye katlanır.
        now.advance(7)
        _ = await source.poll(); _ = await source.poll()
        #expect(await source.poll() == 20)

        // Başarılı okuma her şeyi sıfırlar.
        now.advance(21)
        driver.state.withLock { $0.playback = [playing(9)]; $0.track = .success(song) }
        #expect(await source.poll() == 0.25)
        #expect(await source.health == .ok)
        driver.state.withLock { $0.playback = [.failure(.timedOut)] }
        _ = await source.poll(); _ = await source.poll()
        #expect(await source.poll() == 10)
    }

    @Test func terminationEmitsUnavailableOnce() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        _ = await source.poll()
        let stream = await source.updates()
        await source.handle(.terminated)
        driver.state.withLock { $0.running = false }
        _ = await source.poll()
        await source.stop()
        var all: [SourceUpdate] = []
        for await update in stream { all.append(update) }
        #expect(all.count == 2 && all[1] == .unavailable)
    }

    @Test func commandIsForwardedAndPermissionErrorMarksUnavailable() async throws {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        try await source.send(.next)
        #expect(driver.state.withLock { $0.commands } == [.next])

        driver.state.withLock { $0.commandError = .permissionDenied }
        await #expect(throws: NowPlayingError.permissionDenied) { try await source.send(.pause) }
        #expect(await source.health == .unavailable(reason: "automationDenied"))
    }

    @Test func artworkIsResolvedInBackgroundAndReemitted() async {
        let driver = FakeDriver()
        let bare = Track(source: .music, sourceTrackID: "ID1", title: "A", artist: "X", duration: 200)
        let cover = ArtworkRef.data(Data([0xFF, 0xD8, 0xFF, 0xE0]))
        driver.state.withLock { $0.playback = [playing(4, id: "ID1")]; $0.track = .success(bare); $0.artwork = cover }
        let source = makeSource(driver)
        let stream = await source.updates()
        _ = await source.poll()

        let updates = await next(stream, 2)
        // Önce kapaksız parça hemen yayınlanır, kapak gelince aynı örnekle yeniden yayınlanır.
        #expect(updates[0] == .snapshot(PlayerSnapshot(track: bare, sample: PlaybackSample(position: 4, machTime: 100, state: .playing))))
        #expect(updates[1] == .snapshot(PlayerSnapshot(track: bare.withArtwork(cover), sample: PlaybackSample(position: 4, machTime: 100, state: .playing))))

        // Sonraki okumalar kapaklı parçayı korur ve yeniden kapak istemez.
        _ = await source.poll()
        #expect(driver.state.withLock { $0.artworkRequests } == 1)
    }

    @Test func artworkIsNotRequestedWhenTrackAlreadyHasOne() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        let source = makeSource(driver)
        _ = await source.poll()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(driver.state.withLock { $0.artworkRequests } == 0)
    }

    @Test func runningLoopPollsAndReactsToNotifications() async {
        let driver = FakeDriver()
        driver.state.withLock { $0.playback = [playing(1)]; $0.track = .success(song) }
        var timing = PolledPlayerSource.Timing()
        timing.playing = 0.02
        let source = PolledPlayerSource(driver: driver, timing: timing)
        let stream = await source.updates()
        await source.start()
        #expect(await next(stream, 3).count == 3)   // döngü kendi kendine okuyor

        // Uzun bekleme sırasında bildirim hemen yeni okuma tetikler.
        driver.state.withLock { $0.playback = [.success(DriverPlayback(state: .paused, position: 2, sourceTrackID: "spotify:track:a", machTime: 7))] }
        _ = await next(stream, 1)   // idle aralığına (5 sn) geçiş
        let before = driver.state.withLock { $0.playbackReads }
        driver.send(.changed(nil))
        _ = await next(stream, 1)
        #expect(driver.state.withLock { $0.playbackReads } > before)
        await source.stop()
    }
}
