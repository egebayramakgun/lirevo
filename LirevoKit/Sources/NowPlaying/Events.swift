// SPDX-License-Identifier: GPL-3.0-or-later

import Core

// EventBus olayları: docs/backend_schema.md §6.

/// Çalma durumu veya konum örneği değişti. Tüketiciler: SceneEngine, VisibilityPolicy, DisplayAwake, AudioTap.
public struct PlaybackChanged: BusEvent, Equatable {
    public let sample: PlaybackSample
    public let track: Track?

    public init(sample: PlaybackSample, track: Track?) {
        self.sample = sample
        self.track = track
    }
}

/// Aktif parça değişti. Tüketiciler: Lyrics, Palette, SceneEngine, ClipBuffer.
public struct TrackChanged: BusEvent, Equatable {
    public let track: Track

    public init(track: Track) {
        self.track = track
    }
}

/// Çalan parçanın senkron düzeltmesi değişti: yeni parçada sıfırlandı, kayıtlı değer yüklendi ya da kullanıcı
/// ayarladı. Tüketiciler: menü kaydırıcısı.
public struct TrackOffsetChanged: BusEvent, Equatable {
    public let trackID: String
    /// Saniye, ±2.
    public let offset: Double

    public init(trackID: String, offset: Double) {
        self.trackID = trackID
        self.offset = offset
    }
}
