// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Testing
@testable import NowPlaying

@Suite struct MusicDriverTests {
    @Test func parsesPlaybackWithPersistentID() throws {
        let fields: [ScriptValue] = [.init(string: "playing"), .init(double: 61.5), .init(string: "A1B2C3D4E5F60718")]
        let playback = try MusicDriver.playback(from: fields, machTime: 3)
        #expect(playback == DriverPlayback(state: .playing, position: 61.5, sourceTrackID: "A1B2C3D4E5F60718", machTime: 3))
    }

    @Test func seekingStatesCountAsPlaying() {
        #expect(MusicDriver.state("fast forwarding") == .playing)
        #expect(MusicDriver.state("rewinding") == .playing)
        #expect(MusicDriver.state("Paused") == .paused)
        #expect(MusicDriver.state("???") == nil)
    }

    @Test func stoppedOrMissingPositionIsHandled() throws {
        #expect(try MusicDriver.playback(from: [.init(string: "stopped")], machTime: 1).sourceTrackID == nil)
        // `player position` missing value → 0
        let playback = try MusicDriver.playback(from: [.init(string: "paused"), .init(string: nil), .init(string: "ID")], machTime: 1)
        #expect(playback.position == 0 && playback.state == .paused)
    }

    @Test func parsesTrackWithSecondDuration() {
        let track = MusicDriver.track(from: [
            .init(string: "ID1"), .init(string: "Firuze"), .init(string: "Sezen Aksu"), .init(string: ""), .init(double: 304.2),
        ])
        #expect(track?.source == .music && track?.sourceTrackID == "ID1")
        #expect(track?.duration == 304.2 && track?.album == nil && track?.artwork == nil)
        #expect(MusicDriver.track(from: [.init(string: "ID1"), .init(string: "")]) == nil)
    }

    @Test func acceptsOnlyImageData() {
        #expect(MusicDriver.isImage(Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0])))
        #expect(MusicDriver.isImage(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        #expect(!MusicDriver.isImage(Data()))
        #expect(!MusicDriver.isImage(Data("not an image".utf8)))
        #expect(!MusicDriver.isImage(Data([0xFF, 0xD8, 0xFF])))
    }

    @Test func scriptsAreTimeBoxedAndRethrowPermissionErrors() {
        for script in [MusicDriver.playbackScript, MusicDriver.trackScript, MusicDriver.artworkScript, MusicDriver.currentIDScript, MusicDriver.commandScript(.pause)] {
            #expect(script.contains("application id \"com.apple.Music\""))
            #expect(script.contains("with timeout of 1 seconds"))
            #expect(!script.contains("activate") && !script.contains("launch"))
        }
        for script in [MusicDriver.playbackScript, MusicDriver.trackScript, MusicDriver.artworkScript] {
            #expect(script.contains("if n is -1712 or n is -1743 then error number n"))
        }
    }

    @Test func coalescerFiresImmediatelyThenOnceForTheBurst() async throws {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let coalescer = Coalescer(interval: 0.05) { count.withLock { $0 += 1 } }
        coalescer.signal()
        #expect(count.withLock { $0 } == 1)          // ilk sinyal gecikmesiz
        for _ in 0..<5 { coalescer.signal() }
        #expect(count.withLock { $0 } == 1)          // kopyalar pencere içinde yutulur
        try await Task.sleep(for: .milliseconds(150))
        #expect(count.withLock { $0 } == 2)          // pencere sonunda bir kez daha
    }

    @Test func coalescerSingleSignalFiresOnce() async throws {
        let count = OSAllocatedUnfairLock(initialState: 0)
        let coalescer = Coalescer(interval: 0.05) { count.withLock { $0 += 1 } }
        coalescer.signal()
        try await Task.sleep(for: .milliseconds(150))
        #expect(count.withLock { $0 } == 1)
        coalescer.signal()                             // pencere kapandı: yine hemen
        #expect(count.withLock { $0 } == 2)
    }
}

@Suite struct ITunesArtworkLookupTests {
    private static func response(_ items: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["resultCount": items.count, "results": items])
    }

    private static var good: [String: Any] {[
        "trackName": "Firuze", "artistName": "Sezen Aksu", "trackTimeMillis": 304_000,
        "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/bb/cc/source/100x100bb.jpg",
    ]}

    @Test func picksMatchingResultAndEnlarges() {
        let data = Self.response([
            ["trackName": "Firuze (Karaoke)", "artistName": "Stüdyo Grubu", "trackTimeMillis": 300_000, "artworkUrl100": "https://is1-ssl.mzstatic.com/x/100x100bb.jpg"],
            Self.good,
        ])
        let url = ITunesArtworkLookup.bestMatch(in: data, artist: "Sezen Aksu", title: "Firuze", duration: 304)
        #expect(url?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/bb/cc/source/600x600bb.jpg")
    }

    @Test func rejectsWrongArtistTitleOrDuration() {
        let data = Self.response([Self.good])
        #expect(ITunesArtworkLookup.bestMatch(in: data, artist: "Başka Biri", title: "Firuze", duration: 304) == nil)
        #expect(ITunesArtworkLookup.bestMatch(in: data, artist: "Sezen Aksu", title: "Gidiyorum", duration: 304) == nil)
        #expect(ITunesArtworkLookup.bestMatch(in: data, artist: "Sezen Aksu", title: "Firuze", duration: 200) == nil)
        // Süre bilinmiyorsa (0) süre kontrolü yapılmaz.
        #expect(ITunesArtworkLookup.bestMatch(in: data, artist: "Sezen Aksu", title: "Firuze", duration: 0) != nil)
        // Ekler ve büyük/küçük harf eşleşmeyi bozmaz.
        #expect(ITunesArtworkLookup.bestMatch(in: data, artist: "SEZEN AKSU", title: "Firuze - Remastered 2011", duration: 305) != nil)
    }

    @Test func rejectsUntrustedArtworkURLs() {
        #expect(ITunesArtworkLookup.enlarged("http://is1-ssl.mzstatic.com/a/100x100bb.jpg") == nil)
        #expect(ITunesArtworkLookup.enlarged("https://evil.example/a/100x100bb.jpg") == nil)
        #expect(ITunesArtworkLookup.enlarged("https://mzstatic.com.evil.example/100x100bb.jpg") == nil)
        #expect(ITunesArtworkLookup.enlarged(nil) == nil)
        #expect(ITunesArtworkLookup.bestMatch(in: Data("oops".utf8), artist: "a", title: "b", duration: 1) == nil)
    }

    @Test func searchURLIsHTTPSAndCarriesOnlyTrackInfo() throws {
        let url = try #require(ITunesArtworkLookup.searchURL(artist: "Sezen Aksu & Konuk", title: "Firuze (Live)", country: "tr"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https" && components.host == "itunes.apple.com" && components.path == "/search")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == ["term": "Sezen Aksu Firuze", "entity": "song", "limit": "5", "country": "tr"])
    }

    @Test func fallsBackToDefaultStoreWhenRegionalStoreHasNoMatch() async {
        let requested = OSAllocatedUnfairLock(initialState: [String]())
        let lookup = ITunesArtworkLookup(country: "kr") { url in
            requested.withLock { $0.append(url.query ?? "") }
            return url.query?.contains("country=kr") == true ? Self.response([]) : Self.response([Self.good])
        }
        let url = await lookup.artworkURL(artist: "Sezen Aksu", title: "Firuze", duration: 304)
        #expect(url != nil)
        #expect(requested.withLock { $0 }.count == 2)
    }

    @Test func networkFailureReturnsNil() async {
        let lookup = ITunesArtworkLookup(country: nil) { _ in throw URLError(.notConnectedToInternet) }
        #expect(await lookup.artworkURL(artist: "a", title: "b", duration: 1) == nil)
    }
}
