// SPDX-License-Identifier: GPL-3.0-or-later

import Core

/// Bir kaynağın bildirdiği değişiklik.
public enum SourceUpdate: Sendable, Equatable {
    /// Parça, durum veya konum örneği güncellendi.
    case snapshot(PlayerSnapshot)
    /// Oynatıcı kapandı ya da okunamıyor; son snapshot geçersiz.
    case unavailable
}

/// Bir müzik oynatıcısını izleyen kaynak (docs/trd.md §4.1). Gerçek kaynaklar (`SpotifySource`,
/// `MusicSource`) ve testler/demo için `MockSource` bu protokolü uygular.
///
/// Kurallar:
/// - Oynatıcı çalışmıyorsa kaynak onu **başlatmaz**; `unavailable` bildirir.
/// - `updates()` her çağrıda yeni bir akış verir; yeni abone varsa son durumu hemen alır.
/// - Kaynak hatası uygulamayı düşürmez; durum `health` ile raporlanır.
public protocol NowPlayingSource: HealthReporting {
    nonisolated var player: PlayerSource { get }

    /// İzlemeyi başlatır (bildirim aboneliği, yoklama). Tekrar çağrılması zararsızdır.
    func start() async
    /// İzlemeyi durdurur ve açık akışları bitirir.
    func stop() async

    func updates() async -> AsyncStream<SourceUpdate>

    /// Hemen yeni bir örnek alınmasını ister (ör. seek şüphesi, kullanıcı eylemi sonrası).
    func refresh() async

    /// Oynatıcıya komut gönderir. Oynatıcı çalışmıyorsa veya izin yoksa hata fırlatır.
    func send(_ command: PlaybackCommand) async throws
}

public enum NowPlayingError: Error, Equatable, Sendable {
    case playerNotRunning
    case permissionDenied
    case scriptFailed(code: Int)
    case timedOut
}
