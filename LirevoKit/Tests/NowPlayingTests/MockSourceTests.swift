// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import NowPlaying

private let origin: UInt64 = 1_000_000_000

private func track(_ title: String, artist: String = "Test Artist", duration: TimeInterval = 180, id: String? = nil) -> Track {
    Track(source: .spotify, sourceTrackID: id ?? "spotify:track:\(title)", title: title, artist: artist, duration: duration)
}

/// Akıştan `count` güncelleme toplar (MockSource güncellemeleri eşzamanlı yayınladığı için beklemeden gelir).
private func collect(_ stream: AsyncStream<SourceUpdate>, _ count: Int) async -> [SourceUpdate] {
    var out: [SourceUpdate] = []
    for await update in stream {
        out.append(update)
        if out.count == count { break }
    }
    return out
}

@Suite struct MockSourceTests {
    @Test func timelineProducesEventsInOrder() async throws {
        let a = track("A"), b = track("B")
        let source = MockSource(timeline: MockTimeline([
            .init(at: 0, .play(a)),
            .init(at: 10, .pause),
            .init(at: 15, .resume),
            .init(at: 20, .seek(to: 100)),
            .init(at: 30, .play(b)),
            .init(at: 40, .quit),
        ]), origin: origin)
        await source.start()
        let stream = await source.updates()
        await source.advance(to: 60)

        let updates = await collect(stream, 6)
        guard case let .snapshot(s0) = updates[0], case let .snapshot(s1) = updates[1], case let .snapshot(s2) = updates[2],
              case let .snapshot(s3) = updates[3], case let .snapshot(s4) = updates[4] else {
            Issue.record("beklenen snapshot dizisi gelmedi: \(updates)")
            return
        }
        #expect(s0.track == a && s0.sample.state == .playing && s0.sample.position == 0)
        #expect(s1.sample.state == .paused && abs(s1.sample.position - 10) < 1e-6)
        // Duraklatılmışken konum ilerlemez.
        #expect(s2.sample.state == .playing && abs(s2.sample.position - 10) < 1e-6)
        #expect(s3.track == a && abs(s3.sample.position - 100) < 1e-6 && s3.sample.state == .playing)
        #expect(s4.track == b && s4.sample.position == 0)
        #expect(updates[5] == .unavailable)
        // Zaman damgaları sanal zamana karşılık gelir.
        #expect(abs(HostTime.seconds(from: origin, to: s3.sample.machTime) - 20) < 1e-6)
    }

    @Test func advanceAppliesOnlyStepsUpToTime() async {
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(track("A"))), .init(at: 10, .pause)]), origin: origin)
        await source.advance(to: 5)
        #expect(await source.currentSnapshot?.sample.state == .playing)
        await source.advance(to: 10)
        #expect(await source.currentSnapshot?.sample.state == .paused)
        // Geriye gitmez.
        await source.advance(to: 3)
        #expect(await source.currentVirtualTime == 10)
    }

    @Test func stepsAtSameTimeKeepGivenOrder() async {
        let a = track("A"), b = track("B")
        let source = MockSource(timeline: MockTimeline([.init(at: 5, .play(b)), .init(at: 0, .play(a)), .init(at: 5, .pause)]), origin: origin)
        await source.advance(to: 5)
        let snapshot = await source.currentSnapshot
        #expect(snapshot?.track == b && snapshot?.sample.state == .paused)
    }

    @Test func newSubscriberGetsLatestState() async {
        let a = track("A")
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(a)), .init(at: 5, .quit)]), origin: origin)
        await source.advance(to: 1)
        let first = await collect(await source.updates(), 1)
        #expect(first == [.snapshot(PlayerSnapshot(track: a, sample: PlaybackSample(position: 0, machTime: origin, state: .playing)))])

        await source.advance(to: 6)
        #expect(await collect(await source.updates(), 1) == [.unavailable])
    }

    @Test func everySubscriberReceivesUpdates() async {
        let source = MockSource(timeline: MockTimeline([.init(at: 1, .play(track("A"))), .init(at: 2, .pause)]), origin: origin)
        let one = await source.updates(), two = await source.updates()
        await source.advance(to: 3)
        #expect(await collect(one, 2).count == 2)
        #expect(await collect(two, 2).count == 2)
    }

    @Test func refreshEmitsFreshSampleAtCurrentTime() async {
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(track("A")))]), origin: origin)
        await source.advance(to: 7.5)
        let stream = await source.updates()
        await source.refresh()
        let updates = await collect(stream, 2)
        guard case let .snapshot(fresh) = updates[1] else { Issue.record("snapshot yok"); return }
        #expect(abs(fresh.sample.position - 7.5) < 1e-6)
        #expect(abs(HostTime.seconds(from: origin, to: fresh.sample.machTime) - 7.5) < 1e-6)
        #expect(await source.refreshCount == 1)
    }

    @Test func commandsChangeStateAndAreRecorded() async throws {
        let a = track("A"), b = track("B")
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(a)), .init(at: 100, .play(b))]), origin: origin)
        await source.advance(to: 10)

        try await source.send(.pause)
        #expect(await source.currentSnapshot?.sample.state == .paused)
        try await source.send(.playPause)
        #expect(await source.currentSnapshot?.sample.state == .playing)
        try await source.send(.next)
        #expect(await source.currentSnapshot?.track == b)
        try await source.send(.previous)
        #expect(await source.currentSnapshot?.sample.position == 0)
        #expect(await source.receivedCommands == [.pause, .playPause, .next, .previous])

        // Atlanan adım yeniden uygulanmaz.
        await source.advance(to: 200)
        #expect(await source.currentSnapshot?.track == b)
    }

    @Test func commandFailsWhenPlayerIsNotRunning() async {
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(track("A"))), .init(at: 1, .quit)]), origin: origin)
        await source.advance(to: 2)
        await #expect(throws: NowPlayingError.playerNotRunning) { try await source.send(.play) }
    }

    @Test func stopFinishesStreams() async {
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(track("A")))]), origin: origin)
        let stream = await source.updates()
        await source.advance(to: 1)
        await source.stop()
        var count = 0
        for await _ in stream { count += 1 }
        #expect(count == 1)
    }

    @Test func runPlaysTimelineInRealTime() async {
        let source = MockSource(timeline: MockTimeline([.init(at: 0, .play(track("A"))), .init(at: 0.15, .pause)]))
        let stream = await source.updates()
        let started = HostTime.now()
        await source.run()
        let updates = await collect(stream, 2)
        let elapsed = HostTime.seconds(from: started, to: HostTime.now())
        #expect(elapsed >= 0.14 && elapsed < 2)
        guard case let .snapshot(paused) = updates[1] else { Issue.record("snapshot yok"); return }
        // Örnek zaman damgası gerçek saate bağlı: duraklatma ~0,15 sn konumunda.
        #expect(abs(paused.sample.position - 0.15) < 0.01)
        #expect(HostTime.seconds(from: started, to: paused.sample.machTime) >= 0.14)
    }

    @Test func reportsHealthUnderPlayerSubsystem() async {
        let source = MockSource(player: .music, timeline: MockTimeline([]))
        #expect(source.id == .music)
        #expect(await source.health == .ok)
        await source.setHealth(.unavailable(reason: "permission"))
        #expect(await source.health == .unavailable(reason: "permission"))
    }
}

@Suite struct NowPlayingModelTests {
    @Test func trackIDIgnoresDurationAndDecorations() {
        let a = Track(source: .spotify, sourceTrackID: "x", title: "Song - Remastered 2011", artist: "Band", duration: 200)
        let b = Track(source: .music, sourceTrackID: nil, title: "Song", artist: "Band", duration: 320)
        #expect(a.id == b.id)
        #expect(!a.isSameRecording(as: b))
        let c = Track(source: .music, sourceTrackID: nil, title: "Song", artist: "Band", duration: 201.5)
        #expect(a.isSameRecording(as: c))
    }

    @Test func sameRecordingPrefersPlayerIDWithinOneSource() {
        let a = Track(source: .spotify, sourceTrackID: "spotify:track:1", title: "Song", artist: "Band", duration: 200)
        let b = Track(source: .spotify, sourceTrackID: "spotify:track:2", title: "Song", artist: "Band", duration: 200)
        #expect(!a.isSameRecording(as: b))
    }

    @Test func sampleInterpolatesOnlyWhilePlaying() {
        let playing = PlaybackSample(position: 10, machTime: origin, state: .playing)
        #expect(abs(playing.position(at: HostTime.adding(2.5, to: origin)) - 12.5) < 1e-6)
        let paused = PlaybackSample(position: 10, machTime: origin, state: .paused)
        #expect(paused.position(at: HostTime.adding(2.5, to: origin)) == 10)
    }
}
