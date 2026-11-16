// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Hafif okuma sonucu: tek script çağrısında durum, konum ve oynatıcının parça kimliği.
public struct DriverPlayback: Sendable, Equatable {
    public let state: PlaybackState
    public let position: TimeInterval
    /// Oynatıcının parça kimliği; parça yoksa `nil`.
    public let sourceTrackID: String?
    /// Okumanın yapıldığı host zamanı (çağrı öncesi ve sonrasının ortası).
    public let machTime: UInt64

    public init(state: PlaybackState, position: TimeInterval, sourceTrackID: String?, machTime: UInt64) {
        self.state = state
        self.position = position
        self.sourceTrackID = sourceTrackID
        self.machTime = machTime
    }
}

public enum DriverEvent: Sendable, Equatable {
    /// Oynatıcı durum değişikliği bildirdi. Bildirim konum ve parça bilgisi taşıyorsa (Spotify) snapshot
    /// doludur; taşımıyorsa (Müzik) `nil`'dir ve yalnız "şimdi oku" anlamına gelir.
    case changed(PlayerSnapshot?)
    case launched
    case terminated
}

/// Oynatıcıya özgü erişim katmanı. Yoklama, geri çekilme ve sağlık mantığı `PolledPlayerSource`'tadır.
///
/// Uygulayanlar oynatıcıyı **asla başlatmamalıdır**: `PolledPlayerSource` her çağrıdan önce `isRunning`'e
/// bakar, ama sürücü de çalışmayan oynatıcıya Apple Event göndermemelidir.
public protocol PlayerDriver: Sendable {
    nonisolated var player: PlayerSource { get }
    func isRunning() -> Bool
    /// Otomasyon izni durumu; **istem açmaz** ve çağıranı uzun süre bekletmez (zaman aşımında `.unknown`).
    func automationStatus() async -> AutomationStatus
    /// Kullanıcı eylemiyle: gerekirse izin istemini açar, yanıtı bekler (zaman aşımı yok).
    func requestAutomationAccess() async -> AutomationStatus
    /// Durum, konum ve parça kimliği. `NowPlayingError` fırlatır.
    func readPlayback() async throws -> DriverPlayback
    /// Çalan parçanın bilgisi; parça yoksa `nil`. Hızlı olmalıdır: kapak ucuzsa (ör. URL) burada,
    /// pahalıysa `resolveArtwork` ile verilir.
    func readTrack() async throws -> Track?
    /// `readTrack` kapaksız döndüyse arka planda çağrılır (ham veri okuma, ağ araması). Bulunamazsa `nil`.
    func resolveArtwork(for track: Track) async -> ArtworkRef?
    func perform(_ command: PlaybackCommand) async throws
    /// Oynatıcı bildirimleri ve açılma/kapanma olayları. Akış sonlandığında gözlemciler kaldırılır.
    func events() -> AsyncStream<DriverEvent>
}

extension PlayerDriver {
    public func resolveArtwork(for track: Track) async -> ArtworkRef? { nil }
    public func automationStatus() async -> AutomationStatus { .granted }
    public func requestAutomationAccess() async -> AutomationStatus { await automationStatus() }
}
