// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os

/// Sistem sesi analizi servisi (docs/trd.md §4.4): yakalama kaynağını açar/kapatır, halka arabelleği ayrı bir
/// yüksek öncelikli kuyrukta okur, FFT → EnergyEnvelope → BeatTracker zincirinden geçirip `AnalysisFrame` yayınlar.
///
/// **Yaşam döngüsü**: yakalama yalnız `isEnabled` (kullanıcı izin istemini başlattı) **ve** `isActive` (müzik
/// çalıyor; sonra: sunum hedefi görünür) iken açıktır. Sistem sesi izni için istem açmadan sorgulama yapan public
/// API olmadığından, kullanıcı izin vermeden tap hiç başlatılmaz (açılışta kontrolsüz istem yok).
///
/// **Yedek nabız** (M3-T5): müzik çalarken gerçek ses yoksa (izin istenmedi, tap kurulamadı, 3 sn tam sessizlik,
/// 3 sn hiç örnek gelmedi) `SyntheticPulse` kareleri (`isSynthetic = true`, 60 Hz) yayınlanır; gerçek ses gelince
/// kendiliğinden durur. İkisi aynı anda yayınlanmaz.
///
/// **Sağlık** (`systemAudio`): etkin değilse `unavailable(audioCaptureNotRequested)`; tap kurulamazsa
/// `unavailable(tapFailed)`; çalarken 3 sn tam sıfır örnek gelirse `degraded(audioSilent)` (izin reddi hata
/// üretmez, sıfır örnek verir; oynatıcının sesi 0 da olabilir). Hiç geri çağırma gelmemesi (ses çıkmıyor) hata değildir.
public final class AudioAnalysisService: HealthReporting, @unchecked Sendable {
    public enum HealthReason {
        public static let notRequested = "audioCaptureNotRequested"
        public static let silent = "audioSilent"
        public static let tapFailed = "tapFailed"
    }

    public static let silenceLimit: TimeInterval = 3
    public static let syntheticInterval: TimeInterval = 1.0 / 60
    public let id = SubsystemID.systemAudio

    private let eventBus: EventBus
    private let source: any AudioCaptureSource
    private let queue = DispatchQueue(label: "analysis.audio", qos: .userInteractive)
    private let logger = Log.logger(.audio)
    private let healthState = OSAllocatedUnfairLock(initialState: HealthState.unavailable(reason: HealthReason.notRequested))

    // Yalnız `queue` üzerinde.
    private let ring: AudioRingBuffer
    private let scratch: UnsafeMutableBufferPointer<Float>
    private let framer = SpectrumFramer()
    private var envelope = EnergyEnvelope()
    private var beats = BeatTracker()
    private var enabled: Bool
    private var active = false
    private var probing = false
    private var running = false
    private var timer: DispatchSourceTimer?
    private var outputObserver: DefaultOutputObserver?
    private var silentSeconds: TimeInterval = 0
    private var framesPublished = 0
    private var lastStatsLog = Date()
    private var beatsSinceLog = 0
    private var peakSinceLog: Float = 0

    private var synthetic = SyntheticPulse()
    private var syntheticTimer: DispatchSourceTimer?
    private var tapFailed = false
    private var lastSampleTime: Date?
    private var wordOnsets: WordOnsetSource?
    private let now: @Sendable () -> TimeInterval

    public init(
        eventBus: EventBus, source: any AudioCaptureSource = AudioTapSession(), enabled: Bool,
        now: @escaping @Sendable () -> TimeInterval = { HostTime.seconds(from: 0, to: HostTime.now()) }
    ) {
        self.now = now
        self.eventBus = eventBus
        self.source = source
        self.enabled = enabled
        ring = AudioRingBuffer()
        scratch = .allocate(capacity: 4096)
        scratch.initialize(repeating: 0)
        if enabled { healthState.withLock { $0 = .ok } }
    }

    deinit {
        timer?.cancel()
        syntheticTimer?.cancel()
        source.stop()
        scratch.deallocate()
    }

    public var health: HealthState { healthState.withLock { $0 } }

    /// Kullanıcı sistem sesi analizine izin verdi (istem ilk tap başlatıldığında açılır) ya da kapattı.
    public func setEnabled(_ value: Bool) {
        queue.async { [self] in
            enabled = value
            if !value { setHealth(.unavailable(reason: HealthReason.notRequested)) } else if case .unavailable = health { setHealth(.ok) }
            update()
        }
    }

    /// Kullanıcı eylemi ("İzin ver…"): analizi etkinleştirir ve müzik çalmıyor olsa bile tap'i `probe` süresince
    /// açar; böylece sistem izin istemi tıklama anında çıkar (sonradan sürpriz olarak değil).
    public func requestAccess(probe: TimeInterval = 4) {
        queue.async { [self] in
            enabled = true
            if case .unavailable = health { setHealth(.ok) }
            probing = true
            update()
            queue.asyncAfter(deadline: .now() + probe) { [self] in
                probing = false
                update()
            }
        }
    }

    /// Müzik çalıyor (ve ileride: bir sunum hedefi görünür).
    public func setActive(_ value: Bool) {
        queue.async { [self] in
            active = value
            update()
        }
    }

    /// Yedek nabzın kelime başlangıçları (söz zaman çizelgesi, M5). `nil`: yalnız nefes dalgası.
    public func setWordOnsets(_ source: WordOnsetSource?) {
        queue.async { [self] in wordOnsets = source }
    }

    /// Testler için: yedek nabız açık mı.
    public var isSynthesizing: Bool { queue.sync { syntheticTimer != nil } }

    /// Testler için: kuyruktaki işler bitene kadar bekler ve çalışıp çalışmadığını döndürür.
    public var isRunning: Bool { queue.sync { running } }
    public var overruns: Int { queue.sync { ring.overruns } }

    // MARK: Kuyruk içi

    private func update() {
        let shouldRun = enabled && (active || probing)
        if shouldRun && !running { startCapture() } else if !shouldRun && running { stopCapture() }
        updateSynthetic()
    }

    /// Müzik çalarken gerçek ses yoksa yedek nabzı açar, varsa kapatır.
    private func updateSynthetic() {
        let starved = lastSampleTime.map { Date().timeIntervalSince($0) >= Self.silenceLimit } ?? true
        let noAudio = !enabled || tapFailed || !running || silentSeconds >= Self.silenceLimit || starved
        let needed = active && noAudio
        if needed && syntheticTimer == nil {
            synthetic.reset()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: Self.syntheticInterval, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.emitSynthetic() }
            timer.resume()
            syntheticTimer = timer
            logger.info("Yedek nabız açıldı")
        } else if !needed, let timer = syntheticTimer {
            timer.cancel()
            syntheticTimer = nil
            logger.info("Yedek nabız kapandı")
        }
    }

    private func emitSynthetic() {
        let t = now()
        let onsets = wordOnsets?(t - 0.2, t) ?? []
        eventBus.publish(synthetic.frame(at: t, onsets: onsets))
    }

    private func startCapture() {
        ring.skipToNewest()
        resetPipeline()
        do {
            try source.start(writer: ring.writer)
        } catch {
            logger.error("Tap kurulamadı: \(String(describing: error), privacy: .public)")
            setHealth(.unavailable(reason: HealthReason.tapFailed))
            tapFailed = true
            return
        }
        tapFailed = false
        running = true
        silentSeconds = 0
        lastSampleTime = Date()
        if case .unavailable(HealthReason.tapFailed) = health { setHealth(.ok) }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.drain()
            self?.updateSynthetic()
        }
        timer.resume()
        self.timer = timer
        outputObserver = DefaultOutputObserver(queue: queue) { [weak self] in self?.outputChanged() }
    }

    private func stopCapture() {
        timer?.cancel()
        timer = nil
        outputObserver = nil
        source.stop()
        running = false
        silentSeconds = 0
        lastSampleTime = nil
        // Çalma durdu: sessizlik uyarısı anlamsızlaşır.
        if case .degraded(HealthReason.silent) = health { setHealth(.ok) }
    }

    private func outputChanged() {
        guard running else { return }
        logger.info("Varsayılan çıkış aygıtı değişti; tap yeniden kuruluyor")
        stopCapture()
        startCapture()
    }

    private func resetPipeline() {
        framer.reset()
        envelope.reset()
        beats.reset()
    }

    private func drain() {
        while let chunk = ring.read(into: scratch) {
            if chunk.discontinuity { resetPipeline() }
            lastSampleTime = Date()
            trackSilence(chunk)
            // Sessizlikte (yedek nabız açıkken) gerçek kareler yayınlanmaz; analiz geri dönüşü görmek için sürer.
            let publish = silentSeconds < Self.silenceLimit
            let samples = UnsafeBufferPointer(rebasing: scratch[0..<chunk.count])
            var frames = framer.append(samples, time: chunk.time)
            for i in frames.indices {
                envelope.process(&frames[i])
                beats.process(&frames[i])
                if publish { eventBus.publish(frames[i]) }
            }
            framesPublished += frames.count
            beatsSinceLog += frames.filter(\.beat).count
            peakSinceLog = max(peakSinceLog, chunk.peak)
            if chunk.count < scratch.count { break }
        }
        if Date().timeIntervalSince(lastStatsLog) >= 10 {
            lastStatsLog = Date()
            let tempo = beats.tempoBPM.map { String(format: "%.1f", $0) } ?? "-"
            logger.info("Analiz: \(self.framesPublished, privacy: .public) kare, tempo \(tempo, privacy: .public) BPM, son 10 sn \(self.beatsSinceLog, privacy: .public) vuruş, tepe \(self.peakSinceLog, privacy: .public), taşma \(self.ring.overruns, privacy: .public)")
            beatsSinceLog = 0
            peakSinceLog = 0
        }
    }

    private func trackSilence(_ chunk: AudioRingBuffer.Chunk) {
        // Yalnız müzik çalarken anlamlı (izin denemesi sırasında sessizlik normaldir).
        guard active else { silentSeconds = 0; return }
        if chunk.peak == 0 {
            silentSeconds += Double(chunk.count) / ring.sampleRate
            if silentSeconds >= Self.silenceLimit, health == .ok {
                logger.info("Çalarken \(Self.silenceLimit, privacy: .public) sn tam sessizlik: izin kapalı olabilir")
                setHealth(.degraded(reason: HealthReason.silent))
            }
        } else {
            silentSeconds = 0
            if case .degraded(HealthReason.silent) = health { setHealth(.ok) }
        }
    }

    private func setHealth(_ state: HealthState) {
        let changed = healthState.withLock { current -> Bool in
            guard current != state else { return false }
            current = state
            return true
        }
        if changed { eventBus.publish(HealthChanged(subsystem: id, state: state)) }
    }
}
