// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation
import os

/// Spotify masaüstü uygulamasına AppleScript ve dağıtık bildirimle erişim (docs/trd.md §4.1).
///
/// Ölçülen davranış (docs/spikes/S2.md): `PlaybackStateChanged` bildirimi yalnız durum/parça değişiminde
/// gelir, konum ve parça bilgisini taşır; seek bildirim üretmez. Süre ms cinsindendir; kapak HTTPS URL'sidir.
public struct SpotifyDriver: PlayerDriver {
    public static let bundleIdentifier = "com.spotify.client"
    static let notificationName = Notification.Name("com.spotify.client.PlaybackStateChanged")

    public let player = PlayerSource.spotify
    private let runner = AppleScriptRunner()

    public init() {}

    // Script'ler `with timeout` ile sarılır: oynatıcı yanıt vermezse Apple Event 1 sn'de -1712 ile döner
    // (ek olarak AppleScriptRunner 750 ms'de çağıranı serbest bırakır).
    static let playbackScript = """
        with timeout of 1 seconds
          tell application id "com.spotify.client"
            set s to player state as string
            if s is "stopped" then return {s}
            return {s, player position, id of current track}
          end tell
        end timeout
        """

    static let trackScript = """
        with timeout of 1 seconds
          tell application id "com.spotify.client"
            set t to current track
            return {id of t, name of t, artist of t, album of t, duration of t, artwork url of t}
          end tell
        end timeout
        """

    static func commandScript(_ command: PlaybackCommand) -> String {
        let verb = switch command {
        case .play: "play"
        case .pause: "pause"
        case .playPause: "playpause"
        case .next: "next track"
        case .previous: "previous track"
        }
        return "with timeout of 1 seconds\ntell application id \"com.spotify.client\" to \(verb)\nend timeout"
    }

    public func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier).isEmpty
    }

    public func automationStatus() async -> AutomationStatus {
        await AutomationPermission.check(bundleIdentifier: Self.bundleIdentifier)
    }

    public func requestAutomationAccess() async -> AutomationStatus {
        await AutomationPermission.request(bundleIdentifier: Self.bundleIdentifier)
    }

    public func readPlayback() async throws -> DriverPlayback {
        guard isRunning() else { throw NowPlayingError.playerNotRunning }
        let before = HostTime.now()
        let fields = try await runner.run(Self.playbackScript) { Self.fields($0) }
        let after = HostTime.now()
        return try Self.playback(from: fields, machTime: before + (after - before) / 2)
    }

    public func readTrack() async throws -> Track? {
        guard isRunning() else { throw NowPlayingError.playerNotRunning }
        do {
            let fields = try await runner.run(Self.trackScript) { Self.fields($0) }
            return Self.track(from: fields)
        } catch NowPlayingError.scriptFailed(code: -1728) {
            return nil   // "current track" yok
        }
    }

    public func perform(_ command: PlaybackCommand) async throws {
        guard isRunning() else { throw NowPlayingError.playerNotRunning }
        try await runner.run(Self.commandScript(command)) { _ in }
    }

    public func events() -> AsyncStream<DriverEvent> {
        PlayerEventObserver.stream(
            bundleIdentifier: Self.bundleIdentifier, notification: Self.notificationName
        ) { userInfo in
            Self.snapshot(fromNotification: userInfo, machTime: HostTime.now())
        }
    }

    // MARK: Ayrıştırma (saf fonksiyonlar; testli)

    /// Script sonucunu Sendable alan listesine çevirir (liste değilse tek öğe).
    static func fields(_ descriptor: NSAppleEventDescriptor) -> [ScriptValue] {
        guard descriptor.descriptorType == typeAEList else { return [ScriptValue(descriptor)] }
        guard descriptor.numberOfItems > 0 else { return [] }
        return (1...descriptor.numberOfItems).map { ScriptValue(descriptor.atIndex($0)) }
    }

    static func state(_ text: String?) -> PlaybackState? {
        switch text?.lowercased() {
        case "playing": .playing
        case "paused": .paused
        case "stopped": .stopped
        default: nil
        }
    }

    static func playback(from fields: [ScriptValue], machTime: UInt64) throws -> DriverPlayback {
        guard let state = state(fields.first?.string) else { throw NowPlayingError.scriptFailed(code: 0) }
        guard state != .stopped, fields.count >= 3, let id = fields[2].string, !id.isEmpty else {
            return DriverPlayback(state: .stopped, position: 0, sourceTrackID: nil, machTime: machTime)
        }
        return DriverPlayback(state: state, position: max(0, fields[1].double ?? 0), sourceTrackID: id, machTime: machTime)
    }

    static func track(from fields: [ScriptValue]) -> Track? {
        guard fields.count >= 5, let id = fields[0].string, !id.isEmpty, let title = fields[1].string else { return nil }
        let artwork = fields.count > 5 ? artworkRef(fields[5].string) : nil
        return Track(
            source: .spotify, sourceTrackID: id, title: title, artist: fields[2].string ?? "",
            album: fields[3].string.flatMap { $0.isEmpty ? nil : $0 },
            duration: (fields[4].double ?? 0) / 1000, artwork: artwork)
    }

    /// Yalnız HTTPS kapak adresleri kabul edilir.
    static func artworkRef(_ text: String?) -> ArtworkRef? {
        guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return .url(url)
    }

    /// `PlaybackStateChanged` bildiriminden snapshot. Durum alanı yoksa `nil` (yalnız tetikleyici olur).
    static func snapshot(fromNotification userInfo: [AnyHashable: Any], machTime: UInt64) -> PlayerSnapshot? {
        guard let state = state(userInfo["Player State"] as? String) else { return nil }
        guard state != .stopped, let id = userInfo["Track ID"] as? String, !id.isEmpty,
              let title = userInfo["Name"] as? String else {
            return PlayerSnapshot(track: nil, sample: PlaybackSample(position: 0, machTime: machTime, state: .stopped))
        }
        let durationMs = (userInfo["Duration"] as? NSNumber)?.doubleValue ?? 0
        let position = (userInfo["Playback Position"] as? NSNumber)?.doubleValue ?? 0
        let track = Track(
            source: .spotify, sourceTrackID: id, title: title, artist: (userInfo["Artist"] as? String) ?? "",
            album: (userInfo["Album"] as? String).flatMap { $0.isEmpty ? nil : $0 }, duration: durationMs / 1000)
        return PlayerSnapshot(track: track, sample: PlaybackSample(position: max(0, position), machTime: machTime, state: state))
    }
}

/// AppleScript sonucundaki tek bir değerin Sendable kopyası.
struct ScriptValue: Sendable, Equatable {
    var string: String?
    var double: Double?

    init(string: String? = nil, double: Double? = nil) {
        self.string = string
        self.double = double
    }

    init(_ descriptor: NSAppleEventDescriptor?) {
        guard let descriptor else { return }
        string = descriptor.stringValue
        switch descriptor.descriptorType {
        case typeIEEE64BitFloatingPoint, typeIEEE32BitFloatingPoint, typeSInt32, typeSInt16, typeSInt64, typeUInt32:
            double = descriptor.doubleValue
        default:
            double = descriptor.stringValue.flatMap(Double.init)
        }
    }
}

/// Art arda gelen sinyalleri seyreltir: ilk sinyalde **hemen** çalışır (gecikme eklemez), ardından `interval`
/// boyunca gelenleri yutar; o sırada sinyal geldiyse pencere sonunda bir kez daha çalışır (son durum kaçmaz).
final class Coalescer: Sendable {
    private struct State {
        var windowOpen = false
        var dirty = false
    }

    private let interval: TimeInterval
    private let action: @Sendable () -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "nowplaying.coalescer")

    init(interval: TimeInterval, action: @escaping @Sendable () -> Void) {
        self.interval = interval
        self.action = action
    }

    func signal() {
        let fireNow = state.withLock { s -> Bool in
            if s.windowOpen {
                s.dirty = true
                return false
            }
            s.windowOpen = true
            return true
        }
        guard fireNow else { return }
        action()
        queue.asyncAfter(deadline: .now() + interval) { [state, action] in
            let trailing = state.withLock { s -> Bool in
                let dirty = s.dirty
                s = State()
                return dirty
            }
            if trailing { action() }
        }
    }
}

/// Oynatıcının dağıtık bildirimini ve açılma/kapanma olaylarını tek akışta toplar.
enum PlayerEventObserver {
    private final class Tokens: @unchecked Sendable {
        var distributed: (any NSObjectProtocol)?
        var workspace: [any NSObjectProtocol] = []
    }

    /// - Parameter coalesce: Verilirse bildirimler `.changed(nil)` olarak seyreltilir: ilki hemen, bu süre içinde
    ///   gelen kopyalar pencere sonunda tek olay (Müzik aynı bildirimi ms arayla yineler, docs/spikes/S2.md).
    static func stream(
        bundleIdentifier: String, notification: Notification.Name, coalesce: TimeInterval? = nil,
        parse: @escaping @Sendable ([AnyHashable: Any]) -> PlayerSnapshot?
    ) -> AsyncStream<DriverEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: DriverEvent.self, bufferingPolicy: .bufferingNewest(16))
        let tokens = Tokens()
        let coalescer = coalesce.map { Coalescer(interval: $0) { continuation.yield(.changed(nil)) } }
        tokens.distributed = DistributedNotificationCenter.default().addObserver(
            forName: notification, object: nil, queue: nil
        ) { note in
            if let coalescer {
                coalescer.signal()
            } else {
                continuation.yield(.changed(parse(note.userInfo ?? [:])))
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        func observe(_ name: Notification.Name, _ event: DriverEvent) {
            tokens.workspace.append(workspace.addObserver(forName: name, object: nil, queue: nil) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if app?.bundleIdentifier == bundleIdentifier { continuation.yield(event) }
            })
        }
        observe(NSWorkspace.didLaunchApplicationNotification, .launched)
        observe(NSWorkspace.didTerminateApplicationNotification, .terminated)
        continuation.onTermination = { _ in
            if let token = tokens.distributed { DistributedNotificationCenter.default().removeObserver(token) }
            for token in tokens.workspace { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        }
        return stream
    }
}

extension PolledPlayerSource {
    /// Spotify kaynağı (`SpotifySource`).
    public static func spotify(eventBus: EventBus? = nil) -> PolledPlayerSource {
        PolledPlayerSource(driver: SpotifyDriver(), eventBus: eventBus)
    }
}
