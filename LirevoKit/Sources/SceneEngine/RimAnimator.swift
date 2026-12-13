// SPDX-License-Identifier: GPL-3.0-or-later

import Analysis
import Foundation

/// Çerçeve ışığının animasyon modu (docs/backend_schema.md §4 `rim.animation`, docs/ui_ux_brief.md §7.1).
public enum RimAnimationMode: String, Sendable, CaseIterable {
    /// Vuruşta nabız, vuruş sonrası akış hızlanması, enerji yükselişinde parlama.
    case musicSync
    /// Söze duyarlı (M6-T2): `musicSync` + kelime başlangıçlarında hafif nabız.
    case lyricReactive
    /// "Sabit": akış ve nabız yok; ışık yalnız parametre/renk değişince yeniden çizilir.
    case idle
    /// "Nefes": müzikten bağımsız yavaş yoğunluk dalgası; akış sürer.
    case breathe
}

/// Bir karede ışığa uygulanacak dinamik değerler. Çarpanlar `RimParams`'ın yoğunluk ve düşüş uzunluğuna uygulanır.
public struct RimDynamics: Sendable, Equatable {
    /// Yoğunluk çarpanı (shader sonucu 0…1'e kırpar; 1'in üstü parlak bölgeyi genişletir).
    public var intensityScale: Double
    /// Parıltı (düşüş uzunluğu) çarpanı, 1…`maxGlowScale`.
    public var glowScale: Double
    /// Gradyan akışında kullanılacak zaman (sn); hız değişimleri burada birikir, sıçrama olmaz.
    public var flowTime: Double
    /// Sürekli çizim gerekiyor mu (`idle` modunda hayır).
    public var isContinuous: Bool

    /// Nabzın parıltıyı en çok büyütebileceği oran. Geometri, ışık kesilmesin diye şerit kalınlığını buna göre ayırır.
    public static let maxGlowScale = 1.3

    public init(intensityScale: Double, glowScale: Double, flowTime: Double, isContinuous: Bool) {
        self.intensityScale = intensityScale
        self.glowScale = glowScale
        self.flowTime = flowTime
        self.isContinuous = isContinuous
    }

    public static let neutral = RimDynamics(intensityScale: 1, glowScale: 1, flowTime: 0, isContinuous: true)
}

/// Analiz karelerinden ve zamandan ışık dinamiklerini üretir (M4-T4, docs/trd.md §4.5). Saf değer tipi; zaman
/// `AnalysisFrame.time` ile aynı tabandadır (host saniyesi).
///
/// - Nabız zarfı: `attack` boyunca doğrusal yükselir, `decay` boyunca `(1-u)²` ile söner. Genlik
///   `beatWeight × güven kazancı` (`softFlash` açıksa ×0,6 ve daha yavaş zarf).
/// - Vuruştan sonra akış hızı en çok `flowBoost` katına çıkar, `flowBoostTau` ile normale döner.
/// - `energyRatio > 1.3` iken yoğunluk hedefi ×1,2; `energyTau` ile yumuşatılır.
/// - Sürekli modlarda sonuç `FlashLimiter`'dan geçer (saniyede en fazla 3 flaş; `flashLimit` ile kapatılabilir).
public struct RimAnimator: Sendable {
    public var mode: RimAnimationMode
    /// 0…1 (`motion.beatWeight`).
    public var beatWeight: Double
    /// Işığa duyarlılık için yumuşak flaş (`rim.softFlash`).
    public var softFlash: Bool
    /// 0…1 (`motion.wordWeight`): söze duyarlı modda kelime nabzının genliği.
    public var wordWeight: Double = 0.4

    // Zarf ve yumuşatma sabitleri (sn).
    public static let attack = 0.040
    public static let decay = 0.280
    public static let softAttack = 0.090
    public static let softDecay = 0.450
    public static let softGain = 0.6
    /// Nabzın yoğunluğa ve parıltıya katkısı (tam nabızda).
    public static let pulseIntensity = 0.5
    public static let flowBoost = 1.6
    public static let flowBoostTau = 0.35
    public static let energyThreshold: Float = 1.3
    public static let energyBoost = 1.2
    public static let energyTau = 0.5
    /// Bu kadar süre kare gelmezse enerji hedefi nötre döner.
    public static let frameStaleAfter = 1.0
    public static let breathePeriod = 6.0
    /// Nefes dalgasının en düşük yoğunluk çarpanı (en yüksek 1).
    public static let breatheFloor = 0.65
    /// Kelime nabzı zarfı: vuruştan kısa (kelimeler sık), yumuşak flaşta da aynı.
    public static let wordAttack = 0.030
    public static let wordDecay = 0.200

    private var lastBeatTime: Double?
    private var lastBeatAmplitude = 0.0
    /// Son kelime başlangıcı (host saniyesi).
    public private(set) var lastWordOnset: Double?
    private var energyTarget = 1.0
    private var energy = 1.0
    private var lastFrameTime: Double?
    private var lastTime: Double?
    private var flowTime = 0.0
    private var last = RimDynamics.neutral
    /// Yanıp sönme sınırlayıcı (M4-T5). Varsayılan açık; kullanıcı ayarlardan kapatabilir (`rim.flashLimit`).
    public private(set) var limiter = FlashLimiter()
    public var flashLimit = true
    /// Düşük güç bütçesinde nabız parıltıyı genişletmez (M4-T7); parlaklık değişimi korunur.
    public var limitGlow = false

    /// Işık renklerinden biri doygun kırmızıysa sınırlayıcı daha sıkı eşik kullanır.
    public var saturatedRed: Bool {
        get { limiter.saturatedRed }
        set { limiter.saturatedRed = newValue }
    }

    public init(mode: RimAnimationMode = .musicSync, beatWeight: Double = 0.7, softFlash: Bool = true) {
        self.mode = mode
        self.beatWeight = beatWeight
        self.softFlash = softFlash
    }

    /// Güveni nabız genliğine çevirir. Gerçek müzikte güven çoğu zaman 0,1–0,4 aralığında; 0,5 ve üstü tam genlik.
    public static func confidenceGain(_ confidence: Float) -> Double {
        min(max(Double(confidence) * 2, 0), 1)
    }

    public mutating func ingest(_ frame: AnalysisFrame) {
        lastFrameTime = frame.time
        energyTarget = frame.energyRatio > Self.energyThreshold ? Self.energyBoost : 1
        guard frame.beat else { return }
        lastBeatTime = frame.time
        lastBeatAmplitude = min(max(beatWeight, 0), 1) * Self.confidenceGain(frame.beatConfidence)
    }

    /// Söylenen kelimenin başladığı an (host saniyesi; `SceneEngine` söz durumundan bulur). Yalnız `lyricReactive`
    /// modunda etkilidir.
    public mutating func wordOnset(at time: Double) {
        if let lastWordOnset, time <= lastWordOnset { return }
        lastWordOnset = time
    }

    /// Nabız zarfı, `t`: vuruştan bu yana geçen süre (sn). 0…1.
    public static func envelope(_ t: Double, attack: Double, decay: Double) -> Double {
        guard t >= 0 else { return 0 }
        if t < attack { return t / attack }
        let u = (t - attack) / decay
        return u >= 1 ? 0 : (1 - u) * (1 - u)
    }

    /// `time` anının dinamikleri. Aynı veya daha eski bir zamanla çağrılırsa (birden çok ekran aynı karede sorar)
    /// durum ilerlemez, son sonuç döner.
    public mutating func dynamics(at time: Double) -> RimDynamics {
        if let lastTime, time <= lastTime { return last }
        let dt = lastTime.map { min(time - $0, 0.25) } ?? 0
        lastTime = time

        switch mode {
        case .idle:
            last = RimDynamics(intensityScale: 1, glowScale: 1, flowTime: flowTime, isContinuous: false)
        case .breathe:
            flowTime += dt
            let phase = 0.5 - 0.5 * cos(2 * .pi * time / Self.breathePeriod)
            last = RimDynamics(intensityScale: Self.breatheFloor + (1 - Self.breatheFloor) * phase,
                               glowScale: 1, flowTime: flowTime, isContinuous: true)
        case .musicSync, .lyricReactive:
            // Söze duyarlı (docs/trd.md §4.5): max(vuruş nabzı, kelime nabzı).
            let pulse = mode == .lyricReactive ? max(pulse(at: time), wordPulse(at: time)) : pulse(at: time)
            let sinceBeat = lastBeatTime.map { time - $0 } ?? .infinity
            let boost = sinceBeat >= 0 ? exp(-sinceBeat / Self.flowBoostTau) * min(lastBeatAmplitude / 0.7, 1) : 0
            flowTime += dt * (1 + (Self.flowBoost - 1) * boost)
            let stale = lastFrameTime.map { time - $0 > Self.frameStaleAfter } ?? true
            let target = stale ? 1 : energyTarget
            energy += (target - energy) * (dt > 0 ? 1 - exp(-dt / Self.energyTau) : 0)
            last = RimDynamics(
                intensityScale: energy * (1 + Self.pulseIntensity * pulse),
                glowScale: 1 + (RimDynamics.maxGlowScale - 1) * pulse,
                flowTime: flowTime, isContinuous: true)
        }
        if limitGlow, last.glowScale != 1 {
            last.intensityScale *= last.glowScale
            last.glowScale = 1
        }
        if last.isContinuous, flashLimit {
            let brightness = last.intensityScale * last.glowScale
            last = Self.distribute(last, brightness: limiter.limit(brightness, at: time, dt: dt))
        }
        return last
    }

    /// Sınırlanmış parlaklığı (`yoğunluk × parıltı`) çarpanlara dağıtır: oran ikisine eşit (karekök) bölünür,
    /// parıltı `1…maxGlowScale` aralığında kalır, çarpım korunur.
    public static func distribute(_ d: RimDynamics, brightness: Double) -> RimDynamics {
        let current = d.intensityScale * d.glowScale
        guard current > 0, abs(brightness - current) > 1e-12 else { return d }
        var out = d
        out.glowScale = min(max(d.glowScale * (brightness / current).squareRoot(), 1), RimDynamics.maxGlowScale)
        out.intensityScale = brightness / out.glowScale
        return out
    }

    /// Kelime nabzı 0…`wordWeight`.
    public func wordPulse(at time: Double) -> Double {
        guard let lastWordOnset else { return 0 }
        return min(max(wordWeight, 0), 1) * Self.envelope(time - lastWordOnset, attack: Self.wordAttack, decay: Self.wordDecay)
    }

    /// Anlık nabız değeri 0…1 (genlik dahil).
    public func pulse(at time: Double) -> Double {
        guard let lastBeatTime else { return 0 }
        let t = time - lastBeatTime
        let shape = softFlash
            ? Self.envelope(t, attack: Self.softAttack, decay: Self.softDecay) * Self.softGain
            : Self.envelope(t, attack: Self.attack, decay: Self.decay)
        return lastBeatAmplitude * shape
    }
}

/// Ana iş parçacığında paylaşılan animatör: kareleri alır, ekranlar her çizimde dinamikleri sorar.
@MainActor
public final class RimMotion {
    public private(set) var animator: RimAnimator
    /// Mod veya sürekli çizim gereksinimi değişince (ekranlar ekran saatini başlatır/durdurur).
    public var onContinuityChange: (@MainActor () -> Void)?

    public init(animator: RimAnimator = RimAnimator()) { self.animator = animator }

    public var mode: RimAnimationMode {
        get { animator.mode }
        set {
            guard newValue != animator.mode else { return }
            animator.mode = newValue
            onContinuityChange?()
        }
    }

    public var softFlash: Bool {
        get { animator.softFlash }
        set { animator.softFlash = newValue }
    }

    public var beatWeight: Double {
        get { animator.beatWeight }
        set { animator.beatWeight = newValue }
    }

    public var saturatedRed: Bool {
        get { animator.saturatedRed }
        set { animator.saturatedRed = newValue }
    }

    public var flashLimit: Bool {
        get { animator.flashLimit }
        set { animator.flashLimit = newValue }
    }

    public var wordWeight: Double {
        get { animator.wordWeight }
        set { animator.wordWeight = newValue }
    }

    public func wordOnset(at time: Double) { animator.wordOnset(at: time) }

    public var limitGlow: Bool {
        get { animator.limitGlow }
        set { animator.limitGlow = newValue }
    }

    public var isContinuous: Bool { animator.mode != .idle }

    public func ingest(_ frame: AnalysisFrame) { animator.ingest(frame) }

    public func dynamics(at time: Double) -> RimDynamics { animator.dynamics(at: time) }
}
