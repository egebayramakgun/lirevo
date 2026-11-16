// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import NowPlaying

private func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
    let list = NSAppleEventDescriptor.list()
    for (index, item) in items.enumerated() { list.insert(item, at: index + 1) }
    return list
}

@Suite struct SpotifyDriverTests {
    @Test func parsesPlaybackList() throws {
        let descriptor = list([.init(string: "playing"), .init(double: 42.25), .init(string: "spotify:track:abc")])
        let playback = try SpotifyDriver.playback(from: SpotifyDriver.fields(descriptor), machTime: 7)
        #expect(playback == DriverPlayback(state: .playing, position: 42.25, sourceTrackID: "spotify:track:abc", machTime: 7))
    }

    @Test func stoppedOrMissingTrackHasNoTrackID() throws {
        let stopped = try SpotifyDriver.playback(from: SpotifyDriver.fields(list([.init(string: "stopped")])), machTime: 1)
        #expect(stopped.state == .stopped && stopped.sourceTrackID == nil)
        let noID = try SpotifyDriver.playback(from: [.init(string: "paused"), .init(double: 3), .init(string: "")], machTime: 1)
        #expect(noID.state == .stopped && noID.sourceTrackID == nil)
    }

    @Test func unknownStateIsAnError() {
        #expect(throws: NowPlayingError.scriptFailed(code: 0)) {
            try SpotifyDriver.playback(from: [.init(string: "kAEsomething")], machTime: 1)
        }
    }

    @Test func parsesTrackWithMillisecondDurationAndHTTPSArtwork() {
        let descriptor = list([
            .init(string: "spotify:track:abc"), .init(string: "Rolling in the Deep"), .init(string: "Adele"),
            .init(string: "21"), .init(int32: 228_093), .init(string: "https://i.scdn.co/image/ab67616d0000b273"),
        ])
        let track = SpotifyDriver.track(from: SpotifyDriver.fields(descriptor))
        #expect(track?.sourceTrackID == "spotify:track:abc")
        #expect(track?.title == "Rolling in the Deep" && track?.artist == "Adele" && track?.album == "21")
        #expect(abs((track?.duration ?? 0) - 228.093) < 1e-9)
        #expect(track?.artwork == .url(URL(string: "https://i.scdn.co/image/ab67616d0000b273")!))
    }

    @Test func rejectsNonHTTPSArtwork() {
        #expect(SpotifyDriver.artworkRef("http://i.scdn.co/image/x") == nil)
        #expect(SpotifyDriver.artworkRef("file:///etc/passwd") == nil)
        #expect(SpotifyDriver.artworkRef("") == nil)
        #expect(SpotifyDriver.artworkRef(nil) == nil)
    }

    @Test func notificationBecomesSnapshot() {
        let userInfo: [AnyHashable: Any] = [
            "Player State": "Playing", "Playback Position": 12.5, "Track ID": "spotify:track:abc",
            "Name": "Song", "Artist": "Band", "Album": "Record", "Duration": 200_000, "Has Artwork": true,
        ]
        let snapshot = SpotifyDriver.snapshot(fromNotification: userInfo, machTime: 99)
        #expect(snapshot?.sample == PlaybackSample(position: 12.5, machTime: 99, state: .playing))
        #expect(snapshot?.track?.title == "Song" && snapshot?.track?.duration == 200 && snapshot?.track?.artwork == nil)
    }

    @Test func stoppedNotificationHasNoTrack() {
        let snapshot = SpotifyDriver.snapshot(fromNotification: ["Player State": "Stopped"], machTime: 5)
        #expect(snapshot == PlayerSnapshot(track: nil, sample: PlaybackSample(position: 0, machTime: 5, state: .stopped)))
    }

    @Test func notificationWithoutStateIsOnlyATrigger() {
        #expect(SpotifyDriver.snapshot(fromNotification: [:], machTime: 5) == nil)
    }

    @Test func scriptsNeverLaunchByNameAndAreTimeBoxed() {
        for script in [SpotifyDriver.playbackScript, SpotifyDriver.trackScript, SpotifyDriver.commandScript(.next)] {
            #expect(script.contains("application id \"com.spotify.client\""))
            #expect(script.contains("with timeout of 1 seconds"))
            #expect(!script.contains("activate") && !script.contains("launch"))
        }
        #expect(SpotifyDriver.commandScript(.playPause).contains("playpause"))
        #expect(SpotifyDriver.commandScript(.previous).contains("previous track"))
    }

    @Test func mapsAutomationPermissionStatus() {
        #expect(AutomationPermission.map(0) == .granted)
        #expect(AutomationPermission.map(-1743) == .denied)
        #expect(AutomationPermission.map(-1744) == .notDetermined)
        #expect(AutomationPermission.map(-600) == .targetNotRunning)
        #expect(AutomationPermission.map(-50) == .unknown(-50))
        #expect(AutomationPermission.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    @Test func permissionCheckForAppThatIsNotRunningMakesNoCall() async {
        #expect(AutomationPermission.status(bundleIdentifier: "app.lirevo.tests.does-not-exist") == .targetNotRunning)
        #expect(await AutomationPermission.check(bundleIdentifier: "app.lirevo.tests.does-not-exist") == .targetNotRunning)
    }

    @Test func detachedCheckTimesOutInsteadOfBlocking() async {
        let started = Date()
        let status = await AutomationPermission.runDetached(timeout: 0.1) {
            Thread.sleep(forTimeInterval: 1)
            return .granted
        }
        #expect(status == .unknown(-1712))
        #expect(Date().timeIntervalSince(started) < 0.6)
        #expect(await AutomationPermission.runDetached(timeout: 1) { .denied } == .denied)
    }

    @Test func mapsAppleEventErrorCodes() {
        #expect(AppleScriptRunner.mapError(code: -1743) == .permissionDenied)
        #expect(AppleScriptRunner.mapError(code: -600) == .playerNotRunning)
        #expect(AppleScriptRunner.mapError(code: -1712) == .timedOut)
        #expect(AppleScriptRunner.mapError(code: -1728) == .scriptFailed(code: -1728))
    }
}

@Suite(.serialized) struct AppleScriptRunnerTests {
    // Oynatıcıya dokunmayan saf script'ler: çalıştırıcının kendisini sınar.
    @Test func runsAndParsesResult() async throws {
        let runner = AppleScriptRunner()
        let value = try await runner.run("return {\"a\", 2.5}") { SpotifyDriver.fields($0) }
        #expect(value == [ScriptValue(string: "a"), ScriptValue(string: "2.5", double: 2.5)] || value.count == 2)
        #expect(value.first?.string == "a" && value.last?.double == 2.5)
    }

    @Test func scriptErrorIsMapped() async {
        let runner = AppleScriptRunner()
        await #expect(throws: NowPlayingError.scriptFailed(code: -2700)) {
            try await runner.run("error \"boom\" number -2700") { _ in 0 }
        }
    }

    @Test func compiledScriptIsReusableAcrossCalls() async throws {
        let runner = AppleScriptRunner()
        for expected in [7, 7, 7] {
            #expect(try await runner.run("return 3 + 4") { Int($0.int32Value) } == expected)
        }
    }
}

@Suite struct SerialThreadExecutorTests {
    @Test func slowJobTimesOutWithoutBlockingAndBusyGateFailsFast() async throws {
        let executor = SerialThreadExecutor(name: "test.executor")
        let gate = SerialThreadExecutor.Gate()
        let started = Date()
        await #expect(throws: NowPlayingError.timedOut) {
            try await executor.run(gate: gate, timeout: 0.1) { Thread.sleep(forTimeInterval: 0.6); return 1 }
        }
        #expect(Date().timeIntervalSince(started) < 0.4)

        // İlk iş hâlâ çalışıyor: aynı kapıdan gelen çağrı kuyruğa girmeden hemen döner.
        let second = Date()
        await #expect(throws: NowPlayingError.timedOut) {
            try await executor.run(gate: gate, timeout: 5) { 2 }
        }
        #expect(Date().timeIntervalSince(second) < 0.1)

        // Başka bir kapı (başka oynatıcı) kuyruğa girer ve ilk iş bitince çalışır.
        #expect(try await executor.run(gate: SerialThreadExecutor.Gate(), timeout: 5) { 3 } == 3)
        // İlk iş bittiği için kapı yeniden açık.
        #expect(try await executor.run(gate: gate, timeout: 5) { 4 } == 4)
    }

    @Test func jobsRunOnOneThreadInOrder() async throws {
        let executor = SerialThreadExecutor(name: "test.executor.order")
        var threads = Set<String>()
        for index in 0..<20 {
            let (value, thread) = try await executor.run(gate: SerialThreadExecutor.Gate(), timeout: 5) {
                (index, Thread.current.name ?? "")
            }
            #expect(value == index)
            threads.insert(thread)
        }
        #expect(threads == ["test.executor.order"])
    }

    @Test func jobErrorIsPropagated() async {
        let executor = SerialThreadExecutor(name: "test.executor.error")
        await #expect(throws: NowPlayingError.scriptFailed(code: 42)) {
            try await executor.run(gate: SerialThreadExecutor.Gate(), timeout: 5) { throw NowPlayingError.scriptFailed(code: 42) }
        }
    }
}
