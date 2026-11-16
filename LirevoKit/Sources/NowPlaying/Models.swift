// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

// Alan modelleri: docs/backend_schema.md §5.

public enum PlayerSource: String, Codable, Sendable, CaseIterable {
    case spotify, music

    /// Sistem Durumu'ndaki alt sistem kimliği.
    public var subsystem: SubsystemID {
        switch self {
        case .spotify: .spotify
        case .music: .music
        }
    }
}

public enum ArtworkRef: Hashable, Sendable {
    case url(URL)
    case data(Data)
}

public struct Track: Hashable, Sendable {
    /// Normalize anahtar: `TrackIdentity.trackID` (süreden bağımsız).
    public let id: String
    public let source: PlayerSource
    /// `spotify:track:…` veya Müzik kalıcı kimliği.
    public let sourceTrackID: String?
    public let title: String
    public let artist: String
    public let album: String?
    public let duration: TimeInterval
    public let artwork: ArtworkRef?

    public init(
        source: PlayerSource, sourceTrackID: String?, title: String, artist: String,
        album: String? = nil, duration: TimeInterval, artwork: ArtworkRef? = nil
    ) {
        self.id = TrackIdentity.trackID(artist: artist, title: title)
        self.source = source
        self.sourceTrackID = sourceTrackID
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artwork = artwork
    }

    /// Aynı parçanın kapağı değiştirilmiş kopyası (kimlik korunur).
    public func withArtwork(_ artwork: ArtworkRef?) -> Track {
        Track(source: source, sourceTrackID: sourceTrackID, title: title, artist: artist, album: album, duration: duration, artwork: artwork)
    }

    /// Aynı kayıt mı? Oynatıcının kendi kimliği varsa ona, yoksa normalize kimlik + süreye (±2 sn) bakılır.
    public func isSameRecording(as other: Track) -> Bool {
        if source == other.source, let a = sourceTrackID, let b = other.sourceTrackID { return a == b }
        return id == other.id && abs(duration - other.duration) <= 2
    }
}

public enum PlaybackState: String, Sendable, Codable {
    case playing, paused, stopped
}

/// Bir andaki çalma konumu. `machTime`, `position`'ın okunduğu host zamanıdır (`HostTime`).
public struct PlaybackSample: Sendable, Equatable {
    public let position: TimeInterval
    public let machTime: UInt64
    public let state: PlaybackState

    public init(position: TimeInterval, machTime: UInt64, state: PlaybackState) {
        self.position = position
        self.machTime = machTime
        self.state = state
    }

    /// `time` anında tahmini konum: çalıyorsa doğrusal ilerler, değilse sabit kalır.
    public func position(at time: UInt64, rate: Double = 1) -> TimeInterval {
        guard state == .playing else { return position }
        return max(0, position + HostTime.seconds(from: machTime, to: time) * rate)
    }
}

/// Bir kaynağın o anki tam durumu.
public struct PlayerSnapshot: Sendable, Equatable {
    public let track: Track?
    public let sample: PlaybackSample

    public init(track: Track?, sample: PlaybackSample) {
        self.track = track
        self.sample = sample
    }
}

public enum PlaybackCommand: Sendable, Equatable {
    case play, pause, playPause, next, previous
}
