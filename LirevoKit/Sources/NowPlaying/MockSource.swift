// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// `MockSource`'un oynattığı senaryo: sanal zamanda (saniye) sıralı adımlar.
public struct MockTimeline: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        /// Parçayı verilen konumdan çalmaya başlar (parça değişimi).
        case play(Track, from: TimeInterval = 0)
        case pause
        case resume
        case seek(to: TimeInterval)
        /// Oynatıcı açık ama parça yok.
        case stop
        /// Oynatıcı kapandı.
        case quit
    }

    public struct Step: Sendable, Equatable {
        public let time: TimeInterval
        public let action: Action

        public init(at time: TimeInterval, _ action: Action) {
            self.time = time
            self.action = action
        }
    }

    public let steps: [Step]

    /// Adımlar zamana göre sıralanır; aynı andaki adımlar verildikleri sırayı korur.
    public init(_ steps: [Step]) {
        self.steps = steps.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }
}

/// Sahte kaynak: testlerde ve canlı demoda gerçek oynatıcı yerine geçer.
///
/// İki kullanım:
/// - **Deterministik (testler):** `advance(to:)` sanal zamanı ilerletir, o ana kadarki adımları sırayla
///   uygular ve her biri için güncelleme yayınlar. Gerçek zaman beklenmez.
/// - **Gerçek zamanlı (demo):** `run()` adımları duvar saatine göre oynatır; iptal edilebilir.
///
/// Örneklerin `machTime`'ı `origin + sanal zaman`'dır; `PlaybackClock` gerçek kaynaklardaki gibi çalışır.
public actor MockSource: NowPlayingSource {
    public nonisolated let player: PlayerSource
    public nonisolated let id: SubsystemID

    private let timeline: MockTimeline
    private var origin: UInt64
    private var virtualTime: TimeInterval = 0
    private var nextStep = 0
    private var snapshot: PlayerSnapshot?
    private var isPlayerRunning = true
    private var isStarted = false
    private var subscribers: [UUID: AsyncStream<SourceUpdate>.Continuation] = [:]
    private var currentHealth: HealthState = .ok

    /// Testler için: alınan komutlar, sırayla.
    public private(set) var receivedCommands: [PlaybackCommand] = []
    public private(set) var refreshCount = 0

    public init(player: PlayerSource = .spotify, timeline: MockTimeline, origin: UInt64 = HostTime.now()) {
        self.player = player
        self.id = player.subsystem
        self.timeline = timeline
        self.origin = origin
    }

    public var health: HealthState { currentHealth }

    /// Testler ve Sistem Durumu önizlemesi için sağlık durumunu elle değiştirir.
    public func setHealth(_ state: HealthState) { currentHealth = state }

    /// Sanal zamanın host zamanı karşılığı.
    public func hostTime(at time: TimeInterval) -> UInt64 { HostTime.adding(time, to: origin) }

    public var currentVirtualTime: TimeInterval { virtualTime }
    public var currentSnapshot: PlayerSnapshot? { snapshot }

    // MARK: NowPlayingSource

    public func start() async { isStarted = true }

    public func stop() async {
        isStarted = false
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
        // Yeni abone son durumu hemen alır.
        if let snapshot {
            continuation.yield(.snapshot(snapshot))
        } else if !isPlayerRunning {
            continuation.yield(.unavailable)
        }
        return stream
    }

    public func refresh() async {
        refreshCount += 1
        guard isPlayerRunning, let snapshot else { return }
        // Gerçek kaynak gibi: aynı durum, güncel konum ve zaman damgasıyla yeni örnek.
        let now = hostTime(at: virtualTime)
        let sample = PlaybackSample(position: snapshot.sample.position(at: now), machTime: now, state: snapshot.sample.state)
        emit(PlayerSnapshot(track: snapshot.track, sample: sample))
    }

    public func send(_ command: PlaybackCommand) async throws {
        receivedCommands.append(command)
        guard isPlayerRunning else { throw NowPlayingError.playerNotRunning }
        switch command {
        case .play: apply(.resume, at: virtualTime)
        case .pause: apply(.pause, at: virtualTime)
        case .playPause: apply(snapshot?.sample.state == .playing ? .pause : .resume, at: virtualTime)
        case .next:
            // Senaryodaki bir sonraki parçaya atla (aradaki adımlar atlanır).
            if let index = timeline.steps[nextStep...].firstIndex(where: { if case .play = $0.action { true } else { false } }) {
                nextStep = index + 1
                apply(timeline.steps[index].action, at: virtualTime)
            }
        case .previous:
            if let track = snapshot?.track { apply(.play(track, from: 0), at: virtualTime) }
        }
    }

    // MARK: Zaman

    /// Sanal zamanı `time`'a ilerletir ve o ana kadarki (dahil) adımları uygular. Geriye gitmez.
    public func advance(to time: TimeInterval) {
        guard time >= virtualTime else { return }
        while nextStep < timeline.steps.count, timeline.steps[nextStep].time <= time {
            let step = timeline.steps[nextStep]
            nextStep += 1
            virtualTime = max(virtualTime, step.time)
            apply(step.action, at: virtualTime)
        }
        virtualTime = time
    }

    public func advance(by interval: TimeInterval) { advance(to: virtualTime + interval) }

    /// Kalan adımları gerçek zamanda oynatır. Görev iptal edilirse durur.
    public func run() async {
        // Sanal zamanı şu anki host zamanına bağla ki örnekler gerçek saatle uyuşsun.
        origin = HostTime.adding(-virtualTime, to: HostTime.now())
        while nextStep < timeline.steps.count {
            let wait = timeline.steps[nextStep].time - HostTime.seconds(from: origin, to: HostTime.now())
            if wait > 0 {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            advance(to: max(virtualTime, timeline.steps[nextStep].time))
        }
    }

    // MARK: İç

    private func removeSubscriber(_ key: UUID) { subscribers[key] = nil }

    private func emit(_ new: PlayerSnapshot) {
        snapshot = new
        for continuation in subscribers.values { continuation.yield(.snapshot(new)) }
    }

    private func apply(_ action: MockTimeline.Action, at time: TimeInterval) {
        let now = hostTime(at: time)
        let position = snapshot?.sample.position(at: now) ?? 0
        switch action {
        case let .play(track, from):
            isPlayerRunning = true
            emit(PlayerSnapshot(track: track, sample: PlaybackSample(position: from, machTime: now, state: .playing)))
        case .pause:
            guard isPlayerRunning, let snapshot else { return }
            emit(PlayerSnapshot(track: snapshot.track, sample: PlaybackSample(position: position, machTime: now, state: .paused)))
        case .resume:
            guard isPlayerRunning, let snapshot, snapshot.track != nil else { return }
            emit(PlayerSnapshot(track: snapshot.track, sample: PlaybackSample(position: position, machTime: now, state: .playing)))
        case let .seek(to):
            guard isPlayerRunning, let snapshot else { return }
            emit(PlayerSnapshot(track: snapshot.track, sample: PlaybackSample(position: to, machTime: now, state: snapshot.sample.state)))
        case .stop:
            isPlayerRunning = true
            emit(PlayerSnapshot(track: nil, sample: PlaybackSample(position: 0, machTime: now, state: .stopped)))
        case .quit:
            isPlayerRunning = false
            snapshot = nil
            for continuation in subscribers.values { continuation.yield(.unavailable) }
        }
    }
}
