// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Foundation

/// Apple Müzik uygulamasına AppleScript ve dağıtık bildirimle erişim (docs/trd.md §4.1).
///
/// Ölçülen davranış (docs/spikes/S2.md): `com.apple.Music.playerInfo` bildirimi konum ve kalıcı kimlik
/// taşımaz ve ms arayla yinelenir → yalnız "şimdi oku" tetikleyicisidir; ilki hemen, kopyalar 150 ms'lik
/// pencere sonunda tek olay olarak iletilir.
/// Süre saniye cinsindendir; kapak ham veridir, kapaksız parçada script hata verir.
public struct MusicDriver: PlayerDriver {
    public static let bundleIdentifier = "com.apple.Music"
    static let notificationName = Notification.Name("com.apple.Music.playerInfo")
    static let coalesceInterval: TimeInterval = 0.15
    /// Kabul edilen en büyük ham kapak (bozuk/aşırı veri koruması).
    static let maxArtworkBytes = 20 * 1024 * 1024

    public let player = PlayerSource.music
    private let runner = AppleScriptRunner()
    private let artworkLookup: ITunesArtworkLookup?

    /// - Parameter artworkLookup: Müzik kapak vermezse kullanılacak yedek; `nil` ise ağ araması yapılmaz.
    public init(artworkLookup: ITunesArtworkLookup? = nil) {
        self.artworkLookup = artworkLookup
    }

    // `try` blokları zaman aşımı (-1712) ve izin (-1743) hatalarını yutmamalı: yeniden fırlatılır.
    static let playbackScript = """
        with timeout of 1 seconds
          tell application id "com.apple.Music"
            set s to player state as string
            if s is "stopped" then return {s}
            try
              set i to persistent ID of current track
            on error number n
              if n is -1712 or n is -1743 then error number n
              return {"stopped"}
            end try
            return {s, player position, i}
          end tell
        end timeout
        """

    static let trackScript = """
        with timeout of 1 seconds
          tell application id "com.apple.Music"
            set t to current track
            set d to 0
            try
              set d to duration of t
              if d is missing value then set d to 0
            on error number n
              if n is -1712 or n is -1743 then error number n
            end try
            return {persistent ID of t, name of t, artist of t, album of t, d}
          end tell
        end timeout
        """

    static let artworkScript = """
        with timeout of 1 seconds
          tell application id "com.apple.Music"
            try
              return raw data of artwork 1 of current track
            on error number n
              if n is -1712 or n is -1743 then error number n
              return ""
            end try
          end tell
        end timeout
        """

    /// Kapak verisi okunurken parçanın değişmediğini doğrulamak için.
    static let currentIDScript = """
        with timeout of 1 seconds
          tell application id "com.apple.Music" to return persistent ID of current track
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
        return "with timeout of 1 seconds\ntell application id \"com.apple.Music\" to \(verb)\nend timeout"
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
        let fields = try await runner.run(Self.playbackScript) { SpotifyDriver.fields($0) }
        let after = HostTime.now()
        return try Self.playback(from: fields, machTime: before + (after - before) / 2)
    }

    public func readTrack() async throws -> Track? {
        guard isRunning() else { throw NowPlayingError.playerNotRunning }
        do {
            let fields = try await runner.run(Self.trackScript) { SpotifyDriver.fields($0) }
            return Self.track(from: fields)
        } catch NowPlayingError.scriptFailed(code: -1728) {
            return nil
        }
    }

    public func resolveArtwork(for track: Track) async -> ArtworkRef? {
        if isRunning(), let data = try? await runner.run(Self.artworkScript, parse: { try Self.artworkData($0) }) {
            // Okuma sırasında parça değiştiyse veri başka parçaya aittir.
            let current = try? await runner.run(Self.currentIDScript) { $0.stringValue }
            if current == track.sourceTrackID { return .data(data) }
            return nil
        }
        guard let artworkLookup,
              let url = await artworkLookup.artworkURL(artist: track.artist, title: track.title, duration: track.duration)
        else { return nil }
        return .url(url)
    }

    public func perform(_ command: PlaybackCommand) async throws {
        guard isRunning() else { throw NowPlayingError.playerNotRunning }
        try await runner.run(Self.commandScript(command)) { _ in }
    }

    public func events() -> AsyncStream<DriverEvent> {
        PlayerEventObserver.stream(
            bundleIdentifier: Self.bundleIdentifier, notification: Self.notificationName, coalesce: Self.coalesceInterval
        ) { _ in nil }
    }

    // MARK: Ayrıştırma (saf fonksiyonlar; testli)

    static func state(_ text: String?) -> PlaybackState? {
        switch text?.lowercased() {
        case "playing", "fast forwarding", "rewinding": .playing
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
        guard fields.count >= 5, let id = fields[0].string, !id.isEmpty, let title = fields[1].string, !title.isEmpty else { return nil }
        return Track(
            source: .music, sourceTrackID: id, title: title, artist: fields[2].string ?? "",
            album: fields[3].string.flatMap { $0.isEmpty ? nil : $0 }, duration: max(0, fields[4].double ?? 0))
    }

    /// Ham kapak verisi: yalnız bilinen görsel imzaları (JPEG, PNG, TIFF) ve makul boyut kabul edilir.
    static func artworkData(_ descriptor: NSAppleEventDescriptor) throws -> Data {
        let data = descriptor.data
        guard isImage(data) else { throw NowPlayingError.scriptFailed(code: -1728) }
        return data
    }

    static func isImage(_ data: Data) -> Bool {
        guard data.count >= 8, data.count <= maxArtworkBytes else { return false }
        let head = [UInt8](data.prefix(4))
        return head.starts(with: [0xFF, 0xD8, 0xFF])                 // JPEG
            || head == [0x89, 0x50, 0x4E, 0x47]                      // PNG
            || head == [0x49, 0x49, 0x2A, 0x00] || head == [0x4D, 0x4D, 0x00, 0x2A]   // TIFF
    }
}

extension PolledPlayerSource {
    /// Müzik kaynağı (`MusicSource`). `userAgent` verilirse kapak yedeği için iTunes Search kullanılır.
    public static func music(eventBus: EventBus? = nil, userAgent: String? = nil) -> PolledPlayerSource {
        PolledPlayerSource(
            driver: MusicDriver(artworkLookup: userAgent.map { ITunesArtworkLookup(userAgent: $0) }), eventBus: eventBus)
    }
}
