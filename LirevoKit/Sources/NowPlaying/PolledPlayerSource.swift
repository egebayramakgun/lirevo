// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os

/// Bir `PlayerDriver`'ı yoklayarak ve bildirimlerini dinleyerek `NowPlayingSource` sunar
/// (docs/trd.md §4.1, ölçümler docs/spikes/S2.md). Spotify ve Müzik kaynaklarının ortak mantığıdır.
///
/// - Çalarken `playing` aralığında (1 sn), aksi halde `idle` aralığında (5 sn) okur; bildirim veya
///   `refresh()` gelince hemen okur.
/// - Oynatıcı çalışmıyorsa hiç script gönderilmez ve yoklama durur; açılınca yeniden başlar.
/// - Erişim doğrulanmadan önce izin durumu **istem açmadan** sorgulanır (`AutomationPermission`): izin
///   sorulmamışsa (`automationRequired`) ya da reddedilmişse (`automationDenied`) script gönderilmez, kaynak
///   `unavailable` olur ve durum `idle` aralığında yeniden kontrol edilir (izin verilince kendiliğinden toparlanır).
///   İstem yalnız `requestAccess()` ile açılır. İzin yokken bildirimdeki bilgiler kullanılmaz (kısmi mod yok).
/// - Üst üste `timeoutLimit` (3) zaman aşımı/hata → `degraded`, üstel geri çekilme (10 sn, 20 sn, …).
public actor PolledPlayerSource: NowPlayingSource {
    public struct Timing: Sendable, Equatable {
        public var playing: TimeInterval = 1
        public var idle: TimeInterval = 5
        /// Parça değişiminden sonraki ilk teyit okuması. Oynatıcılar geçiş anında kısa süre eski konumu
        /// bildirebiliyor (docs/manual_tests/M2.md); yanlış konum en fazla bu kadar yaşar.
        public var confirmAfterTrackChange: TimeInterval = 0.25
        public var retryAfterFailure: TimeInterval = 1
        public var backoffBase: TimeInterval = 10
        public var backoffMax: TimeInterval = 160
        public var timeoutLimit = 3

        public init() {}
    }

    public enum HealthReason {
        public static let automationDenied = "automationDenied"
        /// İzin henüz sorulmadı; kullanıcı "İzin ver" demeden script gönderilmez.
        public static let automationRequired = "automationRequired"
        public static let timeouts = "timeouts"
    }

    public nonisolated let player: PlayerSource
    public nonisolated let id: SubsystemID

    private let driver: any PlayerDriver
    private let eventBus: EventBus?
    private let timing: Timing
    private let now: @Sendable () -> UInt64
    private let logger = Log.logger(.nowPlaying)

    private var currentHealth: HealthState = .ok
    private var subscribers: [UUID: AsyncStream<SourceUpdate>.Continuation] = [:]
    private var last: SourceUpdate?
    private var cachedTrack: Track?
    /// En az bir script başarıyla okundu: bildirim içeriğine güvenilebilir.
    private var hasAccess = false
    private var consecutiveFailures = 0
    private var backoffLevel = 0
    private var backoffUntil: UInt64 = 0

    private var artworkTask: Task<Void, Never>?
    private var loopTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var wakeContinuation: CheckedContinuation<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var pendingWake = false

    public init(
        driver: any PlayerDriver, eventBus: EventBus? = nil, timing: Timing = Timing(),
        now: @escaping @Sendable () -> UInt64 = { HostTime.now() }
    ) {
        self.driver = driver
        self.player = driver.player
        self.id = driver.player.subsystem
        self.eventBus = eventBus
        self.timing = timing
        self.now = now
    }

    public var health: HealthState { currentHealth }

    // MARK: NowPlayingSource

    public func start() async {
        guard loopTask == nil else { return }
        let events = driver.events()
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
        }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = await self.poll()
                await self.sleep(delay)
            }
        }
    }

    public func stop() async {
        loopTask?.cancel()
        eventTask?.cancel()
        artworkTask?.cancel()
        loopTask = nil
        eventTask = nil
        wake()
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
    }

    public func updates() async -> AsyncStream<SourceUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: SourceUpdate.self, bufferingPolicy: .bufferingNewest(32))
        let key = UUID()
        subscribers[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(key) }
        }
        if let last { continuation.yield(last) }
        return stream
    }

    public func refresh() async { wake() }

    public func send(_ command: PlaybackCommand) async throws {
        guard driver.isRunning() else { throw NowPlayingError.playerNotRunning }
        do {
            try await driver.perform(command)
        } catch NowPlayingError.permissionDenied {
            denyAccess()
            throw NowPlayingError.permissionDenied
        }
        wake()   // komutun etkisini hemen oku
    }

    // MARK: Yoklama

    /// Bir okuma yapar ve bir sonraki okumaya kadar beklenecek süreyi döndürür;
    /// `nil` = bir olay (bildirim, açılış, `refresh`) gelene kadar yoklama yok.
    func poll() async -> TimeInterval? {
        let signpost = Signposts.nowPlaying.beginInterval("player poll")
        defer { Signposts.nowPlaying.endInterval("player poll", signpost) }
        guard driver.isRunning() else {
            // Oynatıcı kapalı: hata değil, script yok.
            hasAccess = false
            setCachedTrack(nil)
            resetFailures()
            if case .unavailable = currentHealth {} else { setHealth(.ok) }
            emit(.unavailable)
            return nil
        }
        if !hasAccess {
            // Script göndermeden önce: istem açmayan izin kontrolü.
            // M8-T2: `noAutomation` hatası reddedilmiş izni taklit eder.
            switch FaultInjection.isActive(.noAutomation) ? .denied : await driver.automationStatus() {
            case .granted:
                break
            case let .unknown(code):
                // Durum okunamadı (ör. sistem yanıt vermedi): script gönderilmez (istem açabilir); hata sayılır.
                return registerFailure(NowPlayingError.scriptFailed(code: code))
            case .denied:
                denyAccess()
                return timing.idle
            case .notDetermined:
                denyAccess(reason: HealthReason.automationRequired)
                return timing.idle
            case .targetNotRunning:
                emit(.unavailable)
                return nil
            }
        }
        let current = now()
        if current < backoffUntil { return HostTime.seconds(from: current, to: backoffUntil) }

        do {
            let playback = try await driver.readPlayback()
            var trackChanged = false
            if playback.sourceTrackID == nil || playback.state == .stopped {
                setCachedTrack(nil)
            } else if cachedTrack?.sourceTrackID != playback.sourceTrackID {
                setCachedTrack(try await driver.readTrack())
                trackChanged = true
            }
            hasAccess = true
            resetFailures()
            setHealth(.ok)
            let state: PlaybackState = cachedTrack == nil ? .stopped : playback.state
            emit(.snapshot(PlayerSnapshot(
                track: cachedTrack,
                sample: PlaybackSample(position: cachedTrack == nil ? 0 : playback.position, machTime: playback.machTime, state: state))))
            if trackChanged, state == .playing { return min(timing.confirmAfterTrackChange, timing.playing) }
            return state == .playing ? timing.playing : timing.idle
        } catch NowPlayingError.permissionDenied {
            denyAccess()
            return timing.idle
        } catch NowPlayingError.playerNotRunning {
            hasAccess = false
            setCachedTrack(nil)
            emit(.unavailable)
            return nil
        } catch {
            return registerFailure(error)
        }
    }

    private func registerFailure(_ error: any Error) -> TimeInterval {
        consecutiveFailures += 1
        logger.debug("\(self.player.rawValue, privacy: .public) okuma hatası: \(String(describing: error), privacy: .public)")
        guard consecutiveFailures >= timing.timeoutLimit else { return timing.retryAfterFailure }
        consecutiveFailures = 0
        let delay = min(timing.backoffBase * pow(2, Double(backoffLevel)), timing.backoffMax)
        backoffLevel += 1
        backoffUntil = HostTime.adding(delay, to: now())
        setHealth(.degraded(reason: HealthReason.timeouts))
        return delay
    }

    private func resetFailures() {
        consecutiveFailures = 0
        backoffLevel = 0
        backoffUntil = 0
    }

    private func denyAccess(reason: String = HealthReason.automationDenied) {
        hasAccess = false
        setCachedTrack(nil)
        resetFailures()
        setHealth(.unavailable(reason: reason))
        emit(.unavailable)
    }

    /// Kullanıcı eylemi ("İzin ver"): gerekirse izin istemini açar ve sonucu döndürür. İstem açıkken bekler;
    /// zaman aşımı ve hata sayaçlarına girmez. Oynatıcı çalışmıyorsa `targetNotRunning` döner (oynatıcı açılmaz).
    @discardableResult
    public func requestAccess() async -> AutomationStatus {
        guard driver.isRunning() else { return .targetNotRunning }
        let status = await driver.requestAutomationAccess()
        wake()
        return status
    }

    // MARK: Kapak

    /// Önbellekteki parçayı değiştirir; kapaksızsa arka planda kapak çözümü başlatır.
    private func setCachedTrack(_ track: Track?) {
        artworkTask?.cancel()
        artworkTask = nil
        cachedTrack = track
        guard let track, track.artwork == nil else { return }
        artworkTask = Task { [weak self, driver] in
            let artwork = await driver.resolveArtwork(for: track)
            guard !Task.isCancelled, let artwork else { return }
            await self?.artworkResolved(artwork, for: track)
        }
    }

    private func artworkResolved(_ artwork: ArtworkRef, for track: Track) {
        guard let cached = cachedTrack, cached.artwork == nil, cached.isSameRecording(as: track) else { return }
        let updated = cached.withArtwork(artwork)
        cachedTrack = updated
        // Aynı örnekle, kapaklı parçayı yeniden yayınla (saat için değişiklik yok).
        if case let .snapshot(snapshot) = last, snapshot.track != nil {
            emit(.snapshot(PlayerSnapshot(track: updated, sample: snapshot.sample)))
        }
    }

    // MARK: Olaylar

    func handle(_ event: DriverEvent) {
        switch event {
        case let .changed(snapshot):
            // Bildirim içeriği yalnız erişim doğrulandıysa kullanılır (kısmi mod yok). Geri çekilme
            // sırasında da kullanılmaz; her durumda bir teyit okuması tetiklenir.
            if let snapshot, hasAccess, now() >= backoffUntil {
                var merged = snapshot
                if let track = snapshot.track, let cached = cachedTrack, track.isSameRecording(as: cached) {
                    // Bildirimde kapak yok; önbellekteki parçayı (kapaklı) koru.
                    merged = PlayerSnapshot(track: cached, sample: snapshot.sample)
                } else if snapshot.track != nil {
                    setCachedTrack(nil)   // yeni parça: tam bilgi teyit okumasında alınır
                }
                emit(.snapshot(merged))
            }
            wake()
        case .launched:
            wake()
        case .terminated:
            hasAccess = false
            setCachedTrack(nil)
            resetFailures()
            if case .unavailable = currentHealth {} else { setHealth(.ok) }
            emit(.unavailable)
        }
    }

    // MARK: Bekleme / uyandırma

    private func sleep(_ delay: TimeInterval?) async {
        if pendingWake {
            pendingWake = false
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            wakeContinuation = continuation
            if let delay {
                timerTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled else { return }
                    await self?.timerFired()
                }
            }
        }
    }

    private func timerFired() { resume() }

    /// Beklemeyi keser; döngü beklemiyorsa bir sonraki bekleme atlanır.
    private func wake() {
        if wakeContinuation == nil { pendingWake = true }
        resume()
    }

    private func resume() {
        timerTask?.cancel()
        timerTask = nil
        wakeContinuation?.resume()
        wakeContinuation = nil
    }

    // MARK: Yayın

    private func removeSubscriber(_ key: UUID) { subscribers[key] = nil }

    private func emit(_ update: SourceUpdate) {
        // `unavailable` tekrarlanmaz; snapshot'lar her okumada yayınlanır (saat taze örnek ister).
        if update == .unavailable, last == .unavailable { return }
        last = update
        for continuation in subscribers.values { continuation.yield(update) }
    }

    private func setHealth(_ state: HealthState) {
        guard state != currentHealth else { return }
        currentHealth = state
        logger.info("\(self.player.rawValue, privacy: .public) sağlık: \(state.label, privacy: .public)")
        eventBus?.publish(HealthChanged(subsystem: id, state: state))
    }
}
