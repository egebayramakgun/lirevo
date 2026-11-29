// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Core
import NowPlaying
import Observation

/// Ses analizinin son durumu: Sistem Durumu açıklaması ve DEBUG analiz penceresi için.
/// Yalnız bir görünüm açıkken (`start`/`stop`) olaylara abone olur; ekrana saniyede en fazla `maxUpdatesPerSecond`
/// kez yansıtır (analiz ~94 Hz üretir).
@MainActor
@Observable
final class AnalysisMonitor {
    enum Mode: Equatable {
        /// Müzik çalmıyor ya da henüz kare gelmedi.
        case idle
        case analyzing
        /// Yedek nabız (ses yok/izin yok).
        case synthetic
    }

    static let maxUpdatesPerSecond = 30.0

    private(set) var mode: Mode = .idle
    private(set) var bands: [Float] = Array(repeating: 0, count: 32)
    private(set) var rms: Float = 0
    private(set) var flux: Float = 0
    private(set) var tempoBPM: Float?
    private(set) var energyRatio: Float = 1
    /// Son vuruştan bu yana geçen süreye göre 1 → 0 sönen değer (görsel flaş).
    private(set) var beatGlow: Double = 0
    private(set) var beatConfidence: Float = 0
    private(set) var framesPerSecond: Double = 0
    private(set) var beatsPerMinuteObserved: Double = 0

    @ObservationIgnored private let eventBus: EventBus
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var subscribers = 0
    @ObservationIgnored private var lastPublish: Double = -.infinity
    @ObservationIgnored private var lastBeat: Double?
    @ObservationIgnored private var frameTimes: [Double] = []
    @ObservationIgnored private var beatTimes: [Double] = []
    @ObservationIgnored private var lastFrameTime: Double?
    @ObservationIgnored private var playing = false
    @ObservationIgnored private let now: () -> Double

    init(eventBus: EventBus, now: @escaping () -> Double = { HostTime.seconds(from: 0, to: HostTime.now()) }) {
        self.eventBus = eventBus
        self.now = now
    }

    /// Bir görünüm açıldı. Birden fazla görünüm aynı anda abone olabilir.
    func start() {
        subscribers += 1
        guard tasks.isEmpty else { return }
        let frames = eventBus.subscribe(to: AnalysisFrame.self, bufferLimit: 16)
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        tasks = [
            Task { [weak self] in for await frame in frames { self?.ingest(frame) } },
            Task { [weak self] in for await change in playback { self?.setPlaying(change.sample.state == .playing) } },
            // Kare gelmese de (müzik durdu) flaşı söndür ve boşta durumuna geç.
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    self?.tick()
                }
            },
        ]
    }

    func stop() {
        subscribers = max(0, subscribers - 1)
        guard subscribers == 0 else { return }
        tasks.forEach { $0.cancel() }
        tasks = []
    }

    func setPlaying(_ value: Bool) {
        playing = value
        if !value { mode = .idle }
    }

    func ingest(_ frame: AnalysisFrame) {
        let t = now()
        lastFrameTime = t
        frameTimes.append(t)
        frameTimes.removeAll { t - $0 > 1 }
        if frame.beat {
            lastBeat = t
            beatTimes.append(t)
            beatConfidence = frame.beatConfidence
        }
        beatTimes.removeAll { t - $0 > 10 }
        // Ekrana yansıtma sınırı.
        guard t - lastPublish >= 1 / Self.maxUpdatesPerSecond || frame.beat else { return }
        lastPublish = t
        mode = frame.isSynthetic ? .synthetic : .analyzing
        bands = frame.bands
        rms = frame.rms
        flux = frame.flux
        tempoBPM = frame.tempoBPM
        energyRatio = frame.energyRatio
        framesPerSecond = Double(frameTimes.count)
        beatsPerMinuteObserved = Double(beatTimes.count) * 6
        updateGlow(at: t)
    }

    func tick() {
        let t = now()
        updateGlow(at: t)
        if let last = lastFrameTime, t - last > 1 {
            mode = .idle
            framesPerSecond = 0
            rms = 0
            bands = Array(repeating: 0, count: bands.count)
        }
    }

    private func updateGlow(at t: Double) {
        guard let lastBeat else { beatGlow = 0; return }
        beatGlow = max(0, 1 - (t - lastBeat) / 0.3)
    }
}
