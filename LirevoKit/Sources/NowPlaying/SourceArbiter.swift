// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// Kapak sonradan geldi ya da değişti; parça aynı kayıt (docs/backend_schema.md §6). Tüketici: Palette, kart.
public struct ArtworkChanged: BusEvent, Equatable {
    public let track: Track

    public init(track: Track) {
        self.track = track
    }
}

/// Kullanıcının parça başına senkron düzeltmesinin kalıcı deposu. NowPlaying modülü Persistence'ı bilmediği
/// için protokol arkasındadır; uygulama katmanı `AppDatabase` ile uygular.
public protocol TrackOffsetStore: Sendable {
    /// Parçanın çalındığını kaydeder (parça satırı; düzeltme kaydı buna bağlıdır).
    func trackPlayed(_ track: Track) async
    /// Kayıtlı düzeltme (saniye); yoksa `nil`.
    func offset(for track: Track) async -> TimeInterval?
    func setOffset(_ offset: TimeInterval, for track: Track) async
}

/// Birden fazla oynatıcı kaynağından aktif olanı seçer, `PlaybackClock`'u besler ve EventBus olaylarını üretir
/// (docs/trd.md §4.1, docs/prd.md "iki oynatıcı").
///
/// **Seçim kuralı**
/// 1. Kullanıcı bir kaynağı sabitlediyse (`source.pinned`) aktif kaynak odur; o kaynak kapalıyken parça gösterilmez.
/// 2. Aksi halde çalan kaynaklar arasında **durumu en son değişen** aktiftir.
/// 3. Hiçbiri çalmıyorsa mevcut aktif kaynak (parçası duruyorsa) korunur; yoksa parçası olan, durumu en son
///    değişen kaynak seçilir.
///
/// **Yayın kuralı**: her konum örneği saate gider, ama EventBus'a yalnız anlamlı değişiklikler yayınlanır:
/// `PlaybackChanged` (durum, parça, seek veya aktif kaynak değişimi), `TrackChanged` (yeni kayıt),
/// `ArtworkChanged` (aynı kayıt, kapak geldi). Kare başına konum için tüketiciler `PlaybackClock`'u okur.
public actor SourceArbiter {
    public struct State: Sendable, Equatable {
        public var active: PlayerSource?
        public var pinned: PlayerSource?
        public var track: Track?
        public var playback: PlaybackState
        /// Durumu bilinen (çalışan ve okunabilen) kaynaklar.
        public var available: Set<PlayerSource>
    }

    private struct Entry {
        let source: any NowPlayingSource
        var snapshot: PlayerSnapshot?
        var changeSequence = 0
        var task: Task<Void, Never>?
    }

    private let clock: PlaybackClock
    private let eventBus: EventBus
    private let offsetStore: (any TrackOffsetStore)?
    private let now: @Sendable () -> UInt64

    private var entries: [PlayerSource: Entry] = [:]
    private var order: [PlayerSource] = []
    private var sequence = 0
    private var active: PlayerSource?
    private var pinned: PlayerSource?
    private var publishedTrack: Track?
    private var publishedState: PlaybackState = .stopped
    private var offsetTask: Task<Void, Never>?

    public init(
        sources: [any NowPlayingSource], clock: PlaybackClock, eventBus: EventBus,
        pinned: PlayerSource? = nil, offsetStore: (any TrackOffsetStore)? = nil,
        now: @escaping @Sendable () -> UInt64 = { HostTime.now() }
    ) {
        self.clock = clock
        self.eventBus = eventBus
        self.pinned = pinned
        self.offsetStore = offsetStore
        self.now = now
        for source in sources where entries[source.player] == nil {
            entries[source.player] = Entry(source: source)
            order.append(source.player)
        }
    }

    public var state: State {
        State(
            active: active, pinned: pinned, track: publishedTrack, playback: publishedState,
            available: Set(entries.filter { $0.value.snapshot != nil }.keys))
    }

    // MARK: Yaşam döngüsü

    /// Kaynakları başlatır ve güncellemelerini dinlemeye başlar. Tekrar çağrılması zararsızdır.
    public func start() async {
        for player in order {
            guard let entry = entries[player], entry.task == nil else { continue }
            let source = entry.source
            let stream = await source.updates()
            await source.start()
            entries[player]?.task = Task { [weak self] in
                for await update in stream {
                    guard let self else { return }
                    await self.handle(update, from: player)
                }
            }
        }
    }

    public func stop() async {
        offsetTask?.cancel()
        for player in order {
            entries[player]?.task?.cancel()
            entries[player]?.task = nil
            await entries[player]?.source.stop()
        }
    }

    // MARK: Kullanıcı eylemleri

    /// Kaynağı sabitler; `nil` otomatik seçime döner (`source.pinned`).
    public func setPinned(_ player: PlayerSource?) {
        guard player != pinned else { return }
        pinned = player
        reevaluate(updated: nil)
    }

    /// Komutu aktif kaynağa gönderir. Aktif kaynak yoksa sabitlenen, o da yoksa durumu bilinen ilk kaynağa.
    public func send(_ command: PlaybackCommand) async throws {
        let target = active ?? pinned.flatMap { entries[$0] != nil ? $0 : nil } ?? order.first { entries[$0]?.snapshot != nil }
        guard let target, let source = entries[target]?.source else { throw NowPlayingError.playerNotRunning }
        try await source.send(command)
    }

    /// Aktif kaynaktan hemen yeni örnek ister.
    public func refresh() async {
        guard let active, let source = entries[active]?.source else { return }
        await source.refresh()
    }

    /// Senkron düzeltmesini ayarlar (±2 sn) ve çalan parça için kaydeder. Uygulanan değeri döndürür.
    @discardableResult
    public func setUserOffset(_ offset: TimeInterval) async -> TimeInterval {
        let applied = clock.setUserOffset(offset)
        if let track = publishedTrack {
            eventBus.publish(TrackOffsetChanged(trackID: track.id, offset: applied))
            await offsetStore?.setOffset(applied, for: track)
        }
        return applied
    }

    /// Kısayol adımı (±100 ms). Uygulanan yeni değeri döndürür.
    @discardableResult
    public func nudgeUserOffset(by delta: TimeInterval) async -> TimeInterval {
        await setUserOffset(clock.userOffset + delta)
    }

    // MARK: Güncellemeler

    func handle(_ update: SourceUpdate, from player: PlayerSource) {
        guard let entry = entries[player] else { return }
        let old = entry.snapshot
        let new: PlayerSnapshot? = if case let .snapshot(snapshot) = update { snapshot } else { nil }
        entries[player]?.snapshot = new
        if Self.isSignificantChange(from: old, to: new) {
            sequence += 1
            entries[player]?.changeSequence = sequence
        }
        reevaluate(updated: player)
    }

    /// Durum, parça veya erişilebilirlik değişti mi? (Yalnız konum örneği değişimi sayılmaz.)
    private static func isSignificantChange(from old: PlayerSnapshot?, to new: PlayerSnapshot?) -> Bool {
        switch (old, new) {
        case (nil, nil): return false
        case (nil, _), (_, nil): return true
        case let (old?, new?):
            if old.sample.state != new.sample.state { return true }
            switch (old.track, new.track) {
            case (nil, nil): return false
            case let (a?, b?): return !a.isSameRecording(as: b)
            default: return true
            }
        }
    }

    private func choose() -> PlayerSource? {
        if let pinned, entries[pinned] != nil { return pinned }
        let playing = order.filter { entries[$0]?.snapshot?.sample.state == .playing && entries[$0]?.snapshot?.track != nil }
        if let best = playing.max(by: { entries[$0]!.changeSequence < entries[$1]!.changeSequence }) { return best }
        if let active, entries[active]?.snapshot?.track != nil { return active }
        let withTrack = order.filter { entries[$0]?.snapshot?.track != nil }
        return withTrack.max(by: { entries[$0]!.changeSequence < entries[$1]!.changeSequence })
    }

    private func reevaluate(updated: PlayerSource?) {
        let chosen = choose()
        let switched = chosen != active
        active = chosen
        guard switched || updated == chosen else { return }
        publish(chosen.flatMap { entries[$0]?.snapshot }, activeSwitched: switched)
    }

    private func publish(_ snapshot: PlayerSnapshot?, activeSwitched: Bool) {
        guard let snapshot, snapshot.track != nil || snapshot.sample.state != .stopped else {
            // Aktif kaynak yok, kapalı ya da parçasız.
            clock.reset()
            let hadSomething = publishedTrack != nil || publishedState != .stopped
            publishedTrack = nil
            publishedState = .stopped
            offsetTask?.cancel()
            if hadSomething || activeSwitched {
                eventBus.publish(PlaybackChanged(sample: PlaybackSample(position: 0, machTime: now(), state: .stopped), track: nil))
            }
            return
        }

        let update = clock.ingest(snapshot)
        let previousTrack = publishedTrack
        let previousState = publishedState
        publishedTrack = snapshot.track
        publishedState = snapshot.sample.state

        var trackChanged = false
        if let track = snapshot.track {
            if let previousTrack, previousTrack.isSameRecording(as: track) {
                if previousTrack.artwork != track.artwork { eventBus.publish(ArtworkChanged(track: track)) }
            } else {
                trackChanged = true
                loadOffset(for: track)
                eventBus.publish(TrackChanged(track: track))
            }
        } else if previousTrack != nil {
            trackChanged = true
        }

        var isSeek = false
        if case .seek = update { isSeek = true }
        if trackChanged || activeSwitched || isSeek || previousState != snapshot.sample.state {
            eventBus.publish(PlaybackChanged(sample: snapshot.sample, track: snapshot.track))
        }
    }

    /// Yeni parçada düzeltme önce sıfırlanır, sonra kayıtlı değer (varsa) yüklenir.
    private func loadOffset(for track: Track) {
        offsetTask?.cancel()
        clock.setUserOffset(0)
        eventBus.publish(TrackOffsetChanged(trackID: track.id, offset: 0))
        guard let offsetStore else { return }
        offsetTask = Task { [weak self] in
            await offsetStore.trackPlayed(track)
            let stored = await offsetStore.offset(for: track)
            guard !Task.isCancelled, let stored else { return }
            await self?.applyStoredOffset(stored, for: track)
        }
    }

    private func applyStoredOffset(_ offset: TimeInterval, for track: Track) {
        guard let current = publishedTrack, current.isSameRecording(as: track) else { return }
        let applied = clock.setUserOffset(offset)
        eventBus.publish(TrackOffsetChanged(trackID: current.id, offset: applied))
    }
}
