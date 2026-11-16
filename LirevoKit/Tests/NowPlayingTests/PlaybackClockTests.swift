// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import NowPlaying

private let origin: UInt64 = 10_000_000_000
private func host(_ seconds: TimeInterval) -> UInt64 { HostTime.adding(seconds, to: origin) }
private let song = Track(source: .spotify, sourceTrackID: "spotify:track:a", title: "A", artist: "X", duration: 240)

private func snap(_ position: TimeInterval, at time: TimeInterval, _ state: PlaybackState = .playing, track: Track? = song) -> PlayerSnapshot {
    PlayerSnapshot(track: track, sample: PlaybackSample(position: position, machTime: host(time), state: state))
}

/// Deterministik sözde rastgele (testler tekrarlanabilir olsun).
private struct LCG {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

@Suite struct PlaybackClockTests {
    @Test func interpolatesBetweenSamples() {
        let clock = PlaybackClock()
        #expect(clock.ingest(snap(10, at: 0)) == .trackChanged)
        #expect(abs(clock.position(at: host(0.5)) - 10.5) < 1e-6)
        #expect(abs(clock.position(at: host(3)) - 13) < 1e-6)
    }

    /// Kabul ölçütü (M2-T4): sentetik örneklerle sapma ≤ 50 ms. Örnekler 1 sn'de bir, konum okuması
    /// ±30 ms gürültülü (S2'de ölçülen p95 < 10 ms'nin üç katı), okuma zamanı ±100 ms kaymalı.
    @Test func staysWithin50msOfTruthWithNoisySamples() {
        let clock = PlaybackClock()
        var random = LCG(state: 42)
        var maxError = 0.0, maxBackstep = 0.0, maxJump = 0.0
        var previous: Double?
        var nextSample = 0.0
        var t = 0.0
        while t < 120 {
            if t >= nextSample {
                let noise = (random.next() - 0.5) * 0.06
                clock.ingest(snap(5 + t + noise, at: t))
                nextSample = t + 1 + (random.next() - 0.5) * 0.2
            }
            let position = clock.position(at: host(t))
            maxError = max(maxError, abs(position - (5 + t)))
            if let previous {
                maxBackstep = max(maxBackstep, previous - position)
                maxJump = max(maxJump, abs(position - previous - 0.004))
            }
            previous = position
            t += 0.004   // ~240 Hz okuma
        }
        #expect(maxError <= 0.05, "en büyük sapma \(maxError)")
        #expect(maxBackstep <= 1e-9, "konum geriye gitti: \(maxBackstep)")
        // 4 ms'lik adımda süreklilik: düzeltme kare başına en fazla ~0,5 ms ekler/çıkarır.
        #expect(maxJump <= 0.001, "sıçrama \(maxJump)")
    }

    @Test func smallDeviationIsSlewedOver250ms() {
        let clock = PlaybackClock()
        clock.ingest(snap(0, at: 0))
        // 1 sn'de gösterilen 1,000; örnek 1,100 diyor (+100 ms).
        guard case let .corrected(deviation) = clock.ingest(snap(1.1, at: 1)) else { Issue.record("corrected bekleniyordu"); return }
        #expect(abs(deviation - 0.1) < 1e-6)
        #expect(abs(clock.position(at: host(1)) - 1.0) < 1e-6)              // sıçrama yok
        #expect(abs(clock.position(at: host(1.125)) - (1.225 - 0.05)) < 1e-6)  // yarı yolda farkın yarısı kaldı
        #expect(abs(clock.position(at: host(1.25)) - 1.35) < 1e-6)          // 250 ms'de tam yakaladı
        #expect(abs(clock.position(at: host(2)) - 2.1) < 1e-6)
    }

    @Test func correctionNeverRunsBackwards() {
        let clock = PlaybackClock()
        clock.ingest(snap(0, at: 0))
        // Gösterilen 1,000; örnek 0,710 (−290 ms, eşiğin hemen altında): öndeyiz.
        guard case .corrected = clock.ingest(snap(0.71, at: 1)) else { Issue.record("corrected bekleniyordu"); return }
        var previous = clock.position(at: host(1))
        var t = 1.0
        while t < 1.5 {
            t += 0.002
            let now = clock.position(at: host(t))
            #expect(now >= previous - 1e-9)
            previous = now
        }
        #expect(abs(clock.position(at: host(1.5)) - 1.21) < 1e-6)
    }

    @Test func largeDeviationIsSeekAndPublishesEvent() async {
        let bus = EventBus()
        let events = bus.subscribe(to: SeekDetected.self)
        let clock = PlaybackClock(eventBus: bus)
        clock.ingest(snap(10, at: 0))
        let update = clock.ingest(snap(95, at: 1))
        #expect(update == .seek(from: 11, to: 95))
        #expect(abs(clock.position(at: host(1)) - 95) < 1e-6)       // sert atlama
        #expect(abs(clock.position(at: host(1.1)) - 95.1) < 1e-6)   // kaydırma yok

        var iterator = events.makeAsyncIterator()
        let event = await iterator.next()
        #expect(event == SeekDetected(from: 11, to: 95))
    }

    @Test func backwardSeekIsDetected() {
        let clock = PlaybackClock()
        clock.ingest(snap(100, at: 0))
        #expect(clock.ingest(snap(3, at: 1)) == .seek(from: 101, to: 3))
    }

    @Test func pauseFreezesAndResumeContinues() {
        let clock = PlaybackClock()
        clock.ingest(snap(10, at: 0))
        #expect(clock.ingest(snap(12, at: 2, .paused)) == .stateChanged)
        #expect(clock.position(at: host(50)) == 12)
        #expect(clock.reading(at: host(50)).state == .paused)
        #expect(clock.ingest(snap(12, at: 60)) == .stateChanged)
        #expect(abs(clock.position(at: host(61)) - 13) < 1e-6)
    }

    @Test func seekWhilePausedIsReported() {
        let clock = PlaybackClock()
        clock.ingest(snap(10, at: 0, .paused))
        #expect(clock.ingest(snap(80, at: 5, .paused)) == .seek(from: 10, to: 80))
        #expect(clock.position(at: host(9)) == 80)
    }

    @Test func trackChangeResetsWithoutSeekEvent() {
        let clock = PlaybackClock()
        clock.ingest(snap(200, at: 0))
        let other = Track(source: .spotify, sourceTrackID: "spotify:track:b", title: "B", artist: "X", duration: 100)
        #expect(clock.ingest(snap(0, at: 1, track: other)) == .trackChanged)
        #expect(clock.reading(at: host(1.5)).track == other)
        #expect(abs(clock.position(at: host(1.5)) - 0.5) < 1e-6)
    }

    @Test func staleSampleIsIgnored() {
        let clock = PlaybackClock()
        clock.ingest(snap(10, at: 5))
        #expect(clock.ingest(snap(50, at: 4)) == .ignored)
        #expect(abs(clock.position(at: host(6)) - 11) < 1e-6)
    }

    @Test func positionIsClampedToTrackBounds() {
        let clock = PlaybackClock()
        clock.ingest(snap(239, at: 0))
        #expect(clock.position(at: host(30)) == 240)
        #expect(clock.position(at: host(-500)) >= 0)
    }

    @Test func resetStopsTheClock() {
        let clock = PlaybackClock()
        clock.ingest(snap(10, at: 0))
        clock.reset()
        let reading = clock.reading(at: host(5))
        #expect(reading.track == nil && reading.state == .stopped && reading.position == 0)
    }

    @Test func userOffsetShiftsLyricsPositionOnly() {
        let clock = PlaybackClock()
        clock.ingest(snap(10, at: 0))
        #expect(clock.setUserOffset(0.3) == 0.3)
        let reading = clock.reading(at: host(1))
        #expect(abs(reading.position - 11) < 1e-6)
        #expect(abs(reading.lyricsPosition - 11.3) < 1e-6)
    }

    @Test func userOffsetIsClampedAndNudged() {
        let clock = PlaybackClock()
        #expect(clock.setUserOffset(5) == 2)
        #expect(clock.setUserOffset(-5) == -2)
        #expect(abs(clock.nudgeUserOffset(by: 0.1) + 1.9) < 1e-9)
        clock.setUserOffset(1.95)
        #expect(clock.nudgeUserOffset(by: 0.1) == 2)
    }

    @Test func worksEndToEndWithMockSource() async {
        let source = MockSource(timeline: MockTimeline([
            .init(at: 0, .play(song)), .init(at: 10, .seek(to: 100)), .init(at: 20, .pause),
        ]), origin: origin)
        let clock = PlaybackClock()
        let stream = await source.updates()
        await source.advance(to: 30)
        var updates: [PlaybackClock.Update] = []
        for await update in stream {
            if case let .snapshot(snapshot) = update { updates.append(clock.ingest(snapshot)) }
            if updates.count == 3 { break }
        }
        #expect(updates.count == 3 && updates[0] == .trackChanged && updates[2] == .stateChanged)
        guard updates.count == 3, case let .seek(from, to) = updates[1] else { Issue.record("seek bekleniyordu: \(updates)"); return }
        #expect(abs(from - 10) < 1e-6 && to == 100)
        #expect(abs(clock.position(at: host(30)) - 110) < 1e-6)
    }
}
