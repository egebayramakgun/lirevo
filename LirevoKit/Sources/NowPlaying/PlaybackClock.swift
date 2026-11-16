// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os

/// Seek algılandı (docs/backend_schema.md §6). Tüketici: SceneEngine.
public struct SeekDetected: BusEvent, Equatable {
    public let from: TimeInterval
    public let to: TimeInterval

    public init(from: TimeInterval, to: TimeInterval) {
        self.from = from
        self.to = to
    }
}

/// Seyrek konum örneklerinden (≈ 1 sn'de bir, docs/spikes/S2.md) her kare için akıcı çalma konumu üretir
/// (docs/trd.md §4.1).
///
/// - Örnekler arasında doğrusal ilerler: `konum = örnek.konum + (şimdi − örnek.zaman)`.
/// - Yeni örnek gösterilen konumdan `seekThreshold`'dan (300 ms) fazla saparsa seek sayılır: sert atlar ve
///   `SeekDetected` yayınlar.
/// - Daha küçük sapmalar `slewDuration` (250 ms) içinde doğrusal kaydırılarak kapatılır; gösterilen konum
///   sıçramaz ve geriye gitmez.
/// - Kullanıcının parça başına senkron düzeltmesi (`userOffset`, ±2 sn) `lyricsPosition`'a eklenir.
///
/// Her karede okunabilsin diye aktör değildir; durum kısa süreli bir kilitle korunur. Gerçek zamanlı ses
/// iş parçacığından çağrılmamalıdır.
public final class PlaybackClock: Sendable {
    public static let maxUserOffset: TimeInterval = 2

    /// `ingest` sonucunda ne olduğu.
    public enum Update: Sendable, Equatable {
        /// Yeni parça (veya ilk örnek); saat sıfırlandı.
        case trackChanged
        /// Çalma durumu değişti (çal ↔ duraklat ↔ dur).
        case stateChanged
        /// Seek: gösterilen konum `from`'dan `to`'ya sert atladı.
        case seek(from: TimeInterval, to: TimeInterval)
        /// Küçük sapma yumuşak düzeltmeyle kapatılıyor (`deviation` = örnek − gösterilen).
        case corrected(deviation: TimeInterval)
        /// Eski (sırası geçmiş) örnek; yok sayıldı.
        case ignored
    }

    public struct Reading: Sendable, Equatable {
        /// Parçadaki konum (kullanıcı düzeltmesi hariç).
        public let position: TimeInterval
        /// Söz zaman çizelgesinde kullanılacak konum: `position + userOffset`.
        public let lyricsPosition: TimeInterval
        public let state: PlaybackState
        public let track: Track?
    }

    private struct State {
        var track: Track?
        var anchor: PlaybackSample?
        /// Yumuşak düzeltme: `anchor` anında gösterilen − örnek. `slew` süresince doğrusal olarak 0'a iner.
        var residual: TimeInterval = 0
        var slew: TimeInterval = 0.25
        var userOffset: TimeInterval = 0

        func position(at time: UInt64) -> TimeInterval {
            guard let anchor else { return 0 }
            guard anchor.state == .playing else { return anchor.position }
            let dt = HostTime.seconds(from: anchor.machTime, to: time)
            let correction = dt <= 0 ? residual : residual * max(0, 1 - dt / slew)
            let raw = anchor.position + dt + correction
            let upper = (track?.duration).flatMap { $0 > 0 ? $0 : nil } ?? .greatestFiniteMagnitude
            return min(max(0, raw), upper)
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let eventBus: EventBus?
    private let seekThreshold: TimeInterval
    private let slewDuration: TimeInterval

    public init(eventBus: EventBus? = nil, seekThreshold: TimeInterval = 0.3, slewDuration: TimeInterval = 0.25) {
        self.eventBus = eventBus
        self.seekThreshold = seekThreshold
        self.slewDuration = slewDuration
    }

    // MARK: Okuma

    public func position(at time: UInt64 = HostTime.now()) -> TimeInterval {
        state.withLock { $0.position(at: time) }
    }

    public func reading(at time: UInt64 = HostTime.now()) -> Reading {
        state.withLock { s in
            let position = s.position(at: time)
            return Reading(
                position: position, lyricsPosition: position + s.userOffset,
                state: s.anchor?.state ?? .stopped, track: s.track)
        }
    }

    // MARK: Örnek alma

    /// Kaynaktan gelen yeni durumu işler.
    @discardableResult
    public func ingest(_ snapshot: PlayerSnapshot) -> Update {
        let sample = snapshot.sample
        let update = state.withLock { s -> Update in
            let sameTrack: Bool = switch (s.track, snapshot.track) {
            case (nil, nil): true
            case let (old?, new?): old.isSameRecording(as: new)
            default: false
            }
            guard sameTrack, let previous = s.anchor else {
                s.track = snapshot.track
                s.anchor = sample
                s.residual = 0
                return .trackChanged
            }
            // Meta veri güncellenmiş olabilir (ör. kapak sonradan geldi); kimlik aynı.
            s.track = snapshot.track
            guard sample.machTime >= previous.machTime else { return .ignored }

            let displayed = s.position(at: sample.machTime)
            let deviation = sample.position - displayed

            if previous.state != .playing || sample.state != .playing {
                // Durum değişimi veya duraklatılmışken okuma: yumuşatılacak hareket yok, sert al.
                s.anchor = sample
                s.residual = 0
                if abs(deviation) > seekThreshold { return .seek(from: displayed, to: sample.position) }
                return previous.state != sample.state ? .stateChanged : .corrected(deviation: deviation)
            }

            s.anchor = sample
            if abs(deviation) > seekThreshold {
                s.residual = 0
                return .seek(from: displayed, to: sample.position)
            }
            // Gösterilen konum sürekliliğini koru: fark `slew` içinde eritilir. Öndeysek (residual > 0)
            // kaydırma hızı 1 − residual/slew olur; geriye gitmemesi için süre gerekirse uzatılır.
            s.residual = -deviation
            s.slew = max(slewDuration, -deviation)
            return .corrected(deviation: deviation)
        }
        if case let .seek(from, to) = update { eventBus?.publish(SeekDetected(from: from, to: to)) }
        return update
    }

    /// Kaynak kullanılamaz oldu (oynatıcı kapandı): saat durur, parça bilgisi silinir.
    public func reset() {
        state.withLock { s in
            s.track = nil
            s.anchor = nil
            s.residual = 0
        }
    }

    // MARK: Kullanıcı düzeltmesi (prd N-03)

    public var userOffset: TimeInterval { state.withLock { $0.userOffset } }

    /// Parça başına senkron düzeltmesini ayarlar; ±2 sn'ye kırpılır. Pozitif değer sözleri öne alır.
    @discardableResult
    public func setUserOffset(_ offset: TimeInterval) -> TimeInterval {
        let clamped = min(max(offset, -Self.maxUserOffset), Self.maxUserOffset)
        state.withLock { $0.userOffset = clamped }
        return clamped
    }

    /// Kısayolla ±100 ms adım (prd N-03). Yeni değeri döndürür.
    @discardableResult
    public func nudgeUserOffset(by delta: TimeInterval) -> TimeInterval {
        state.withLock { s in
            s.userOffset = min(max(s.userOffset + delta, -Self.maxUserOffset), Self.maxUserOffset)
            return s.userOffset
        }
    }
}
