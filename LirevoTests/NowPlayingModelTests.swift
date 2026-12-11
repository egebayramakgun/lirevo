// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation
import NowPlaying
import Palette
import Testing
@testable import Lirevo

@MainActor
@Suite struct NowPlayingModelTests {
    private let song = Track(source: .spotify, sourceTrackID: "spotify:track:a", title: "Şarkı", artist: "Grup", duration: 200)
    private let other = Track(source: .music, sourceTrackID: "M1", title: "Other", artist: "Band", duration: 100)

    private func make(sources: [any NowPlayingSource] = [], fetch: @escaping @Sendable (URL) async -> Data? = { _ in nil })
        -> (NowPlayingModel, SourceArbiter, PlaybackClock, EventBus, UserDefaults) {
        let bus = EventBus()
        let clock = PlaybackClock()
        let arbiter = SourceArbiter(sources: sources, clock: clock, eventBus: bus)
        let defaults = UserDefaults(suiteName: "LirevoTests.\(UUID().uuidString)")!
        let model = NowPlayingModel(arbiter: arbiter, clock: clock, eventBus: bus, defaults: defaults, fetchImage: fetch)
        return (model, arbiter, clock, bus, defaults)
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private static func png() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    @Test func showsTrackAndClearsWhenStopped() {
        let (model, _, _, _, _) = make()
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 3, machTime: 1, state: .playing), track: song))
        #expect(model.item == .init(title: "Şarkı", artist: "Grup", source: .spotify, trackID: song.id))
        #expect(model.state == .playing)
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: 2, state: .stopped), track: nil))
        #expect(model.item == nil && model.state == .stopped && model.artwork == nil)
    }

    /// M5-T14 kabul ölçütü: parça değişince kaydırıcı o parçanın düzeltmesini gösterir; olay parçadan önce ya da sonra
    /// gelebilir, başka parçanın olayı yok sayılır.
    @Test func syncSliderFollowsTrackOffset() {
        let (model, _, _, _, _) = make()
        let playing = PlaybackSample(position: 0, machTime: 1, state: .playing)
        model.apply(PlaybackChanged(sample: playing, track: song))
        model.apply(TrackOffsetChanged(trackID: song.id, offset: -0.3))
        #expect(model.userOffset == -0.3)

        // Olay parça değişiminden önce geldi (ayrı akışlar): yeni parça gelince uygulanır.
        model.apply(TrackOffsetChanged(trackID: other.id, offset: 0.5))
        #expect(model.userOffset == -0.3)
        model.apply(PlaybackChanged(sample: playing, track: other))
        #expect(model.userOffset == 0.5)

        // Kaydı olmayan parçaya dönüş: olay gelmeden 0, kayıtlı değer gelince o.
        model.apply(PlaybackChanged(sample: playing, track: song))
        #expect(model.userOffset == 0)
        model.apply(TrackOffsetChanged(trackID: other.id, offset: 1))
        #expect(model.userOffset == 0)
        model.apply(TrackOffsetChanged(trackID: song.id, offset: -0.3))
        #expect(model.userOffset == -0.3)
    }

    /// Kaydırıcı hakem üzerinden saate ve olaya ulaşır; sıfırla 0'a döndürür.
    @Test func sliderChangesReachClockAndReset() async {
        let (model, _, clock, _, _) = make()
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: 1, state: .playing), track: song))
        model.setUserOffset(0.74)
        #expect(model.userOffset == 0.7)
        #expect(await eventually { abs(clock.userOffset - 0.7) < 1e-9 })
        model.setUserOffset(0)
        #expect(await eventually { clock.userOffset == 0 && model.userOffset == 0 })
    }

    @Test func artworkFromDataAndURL() async {
        let data = Self.png()
        let (model, _, _, _, _) = make(fetch: { _ in data })
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: 1, state: .playing), track: song.withArtwork(.data(data))))
        #expect(model.artwork != nil)
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: 1, state: .playing),
                                    track: other.withArtwork(.url(URL(string: "https://i.scdn.co/image/x")!))))
        #expect(await eventually { model.artwork != nil })
    }

    @Test func paletteAppliesOnlyToCurrentTrackAndResetsOnTrackChange() {
        let (model, _, _, _, _) = make()
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: 1, state: .playing), track: song))
        model.apply(PaletteReady(trackID: "someone-else", palette: .fallback, extracted: nil))
        #expect(model.palette == nil)
        model.apply(PaletteReady(trackID: song.id, palette: .fallback, extracted: nil))
        #expect(model.palette == .fallback)
        model.apply(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: 2, state: .playing), track: other))
        #expect(model.palette == nil)
    }

    @Test func offsetIsRoundedClampedAndAppliedToClock() async {
        let (model, _, clock, _, _) = make()
        model.setUserOffset(0.34)
        #expect(model.userOffset == 0.3)
        #expect(await eventually { abs(clock.userOffset - 0.3) < 1e-9 })
        model.setUserOffset(7)
        #expect(model.userOffset == 2)
        #expect(NowPlayingModel.formattedOffset(0.3) == "+0.3")
        #expect(NowPlayingModel.formattedOffset(-1.25) == "-1.2" || NowPlayingModel.formattedOffset(-1.25) == "-1.3")
        #expect(NowPlayingModel.formattedOffset(0.04) == "0.0")
    }

    @Test func pinningPersistsAndReachesArbiter() async {
        let (model, arbiter, _, _, defaults) = make()
        model.setPinned(.music)
        #expect(defaults.string(forKey: NowPlayingModel.pinnedKey) == "music")
        var applied = false
        for _ in 0..<100 where !applied {
            applied = await arbiter.state.pinned == .music
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(applied)
        model.setPinned(nil)
        #expect(defaults.string(forKey: NowPlayingModel.pinnedKey) == nil)
    }

    @Test func storedPinIsAppliedOnStart() async {
        let bus = EventBus()
        let arbiter = SourceArbiter(sources: [], clock: PlaybackClock(), eventBus: bus)
        let defaults = UserDefaults(suiteName: "LirevoTests.\(UUID().uuidString)")!
        defaults.set("spotify", forKey: NowPlayingModel.pinnedKey)
        let model = NowPlayingModel(arbiter: arbiter, clock: PlaybackClock(), eventBus: bus, defaults: defaults)
        #expect(model.pinned == .spotify)
        model.start()
        defer { model.stop() }
        var applied = false
        for _ in 0..<100 where !applied {
            applied = await arbiter.state.pinned == .spotify
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(applied)
    }

    @Test func failedCommandIsReported() async {
        let (model, _, _, _, _) = make()
        model.send(.next)
        #expect(await eventually { model.commandFailed })
    }

    @Test func endToEndFromMockSource() async {
        let source = MockSource(player: .spotify, timeline: MockTimeline([.init(at: 0, .play(song))]))
        let (model, arbiter, _, _, _) = make(sources: [source])
        model.start()
        defer { model.stop() }
        await arbiter.start()
        await source.advance(to: 1)
        #expect(await eventually { model.item?.title == "Şarkı" })
        model.send(.pause)
        #expect(await eventually { model.state == .paused })
        #expect(await source.receivedCommands == [.pause])
        await arbiter.stop()
    }
}
