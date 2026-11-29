// SPDX-License-Identifier: GPL-3.0-or-later

import Accelerate
import Foundation

/// Bantların dB → 0…1 ölçeği: tam ölçekli sinüs 0 dB → 1, `floorDB` ve altı → 0.
public enum SpectrumScale {
    public static let floorDB: Float = -70

    public static func normalized(_ db: Float) -> Float { min(max((db - floorDB) / -floorDB, 0), 1) }
}

/// Tek bir pencerenin spektral özeti.
public struct Spectrum: Sendable, Equatable {
    public var rms: Float
    public var bands: [Float]
    public var bandDB: [Float]
    public var flux: Float
}

/// 2048 örneklik Hann pencereli FFT ile bant enerjisi, RMS ve spektral akı (docs/trd.md §4.4).
///
/// Bir kuyrukta (tek iş parçacığı) kullanılır; ara bellekler başta ayrılır, `analyze` kare başına ayırma yapmaz
/// (çıktı dizileri hariç). Gerçek zamanlı ses iş parçacığında çağrılmaz.
public final class FFTAnalyzer {
    public static let windowSize = 2048
    public static let hopSize = 512
    public static let bandCount = 32
    public static let lowestFrequency = 30.0
    public static let highestFrequency = 16_000.0

    public let sampleRate: Double
    /// Bant başına [başlangıç, bitiş) FFT kutusu aralıkları.
    public let bandBins: [Range<Int>]

    private let log2n = vDSP_Length(11)
    private let setup: FFTSetup
    private var window: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var logMagnitude: [Float]
    private var previousLogMagnitude: [Float]
    private var hasPrevious = false
    private let fluxBins: Range<Int>
    /// Tam ölçekli, kutuya denk gelen sinüsün Hann penceresi ve `zrip` ölçeğiyle bant gücü (0 dB referansı).
    private let referencePower: Float
    private let windowSum: Float

    public init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate
        let n = Self.windowSize
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        windowed = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        power = [Float](repeating: 0, count: n / 2)
        logMagnitude = [Float](repeating: 0, count: n / 2)
        previousLogMagnitude = [Float](repeating: 0, count: n / 2)
        bandBins = Self.makeBands(sampleRate: sampleRate)
        fluxBins = bandBins.first!.lowerBound..<bandBins.last!.upperBound
        // Kutuya denk gelen A genlikli sinüs: DFT tepe kutusu A·Σw/2, iki komşusu yarısı; zrip çıktısı 2 kat.
        // Σw: vDSP_HANN_NORM penceresi birim güce ölçeklidir (tepe ≈ 1,63), toplamı ölçülerek kullanılır.
        // Bant gücü = tepe² · (1 + ¼ + ¼). Sinüs bant sınırına düşerse bir komşu yan banda geçer: −0,8 dB'ye kadar.
        var windowSum: Float = 0
        vDSP_sve(window, 1, &windowSum, vDSP_Length(n))
        self.windowSum = windowSum
        referencePower = windowSum * windowSum * 1.5
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// 32 log aralıklı bant; her banda en az bir kutu (alt bantlar bir kutudan dar olduğu için kaydırılır).
    static func makeBands(sampleRate: Double) -> [Range<Int>] {
        let binHz = sampleRate / Double(windowSize)
        let maxBin = windowSize / 2
        let ratio = pow(highestFrequency / lowestFrequency, 1 / Double(bandCount))
        var edges: [Int] = []
        var previous = max(1, Int((lowestFrequency / binHz).rounded()))
        edges.append(previous)
        for i in 1...bandCount {
            let f = lowestFrequency * pow(ratio, Double(i))
            let bin = min(maxBin, max(previous + 1, Int((f / binHz).rounded())))
            edges.append(bin)
            previous = bin
        }
        return (0..<bandCount).map { edges[$0]..<edges[$0 + 1] }
    }

    /// Bandın merkez frekansı (Hz), kutu aralığının ortası.
    public func centerFrequency(ofBand index: Int) -> Double {
        let r = bandBins[index]
        return (Double(r.lowerBound) + Double(r.upperBound - 1)) / 2 * sampleRate / Double(Self.windowSize)
    }

    /// `windowSize` örneklik pencereyi analiz eder. Akı, bir önceki çağrıya göre hesaplanır (ilk çağrıda 0).
    public func analyze(_ samples: UnsafeBufferPointer<Float>) -> Spectrum {
        precondition(samples.count == Self.windowSize)
        let n = Self.windowSize
        var rms: Float = 0
        vDSP_rmsqv(samples.baseAddress!, 1, &rms, vDSP_Length(n))
        vDSP_vmul(samples.baseAddress!, 1, window, 1, &windowed, 1, vDSP_Length(n))

        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                // Kutu 0'ın imajiner kısmı Nyquist'i taşır (paketleme); bantlar kutu 1'den başlar, sıfırla.
                im[0] = 0
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }

        var bandDB = [Float](repeating: SpectrumScale.floorDB, count: Self.bandCount)
        var bands = [Float](repeating: 0, count: Self.bandCount)
        for (i, range) in bandBins.enumerated() {
            var sum: Float = 0
            for k in range { sum += power[k] }
            let db = sum > 0 ? 10 * log10(sum / referencePower) : -200
            bandDB[i] = max(db, -200)
            bands[i] = SpectrumScale.normalized(db)
        }

        // Akı: log(1 + 1000·|X|/ölçek) pozitif değişimin ortalaması (ölçek: tam ölçekli sinüs tepe kutusu).
        let scale = windowSum
        var flux: Float = 0
        for k in fluxBins {
            let magnitude = power[k].squareRoot() / scale
            let value = log1p(1000 * magnitude)
            if hasPrevious { flux += max(0, value - previousLogMagnitude[k]) }
            logMagnitude[k] = value
        }
        flux /= Float(fluxBins.count)
        swap(&logMagnitude, &previousLogMagnitude)
        hasPrevious = true

        return Spectrum(rms: rms, bands: bands, bandDB: bandDB, flux: flux)
    }

    public func analyze(_ samples: [Float]) -> Spectrum {
        samples.withUnsafeBufferPointer { analyze($0) }
    }

    /// Akı geçmişini sıfırlar (ör. tap yeniden kurulduğunda).
    public func reset() { hasPrevious = false }
}

/// Keyfi büyüklükte gelen mono örneklerden `hopSize` adımla `windowSize` pencereler kurar ve her pencere için
/// zaman damgalı `AnalysisFrame` üretir. Tek kuyrukta kullanılır.
public final class SpectrumFramer {
    public let analyzer: FFTAnalyzer
    private var buffer: [Float]
    private var filled = 0
    private var sinceLastFrame = 0

    public init(analyzer: FFTAnalyzer = FFTAnalyzer()) {
        self.analyzer = analyzer
        buffer = [Float](repeating: 0, count: FFTAnalyzer.windowSize)
    }

    /// - Parameters:
    ///   - samples: mono örnekler.
    ///   - time: `samples`'ın **ilk** örneğinin zamanı (saniye, `HostTime` tabanı).
    /// - Returns: Bu parçayla tamamlanan kareler (sırayla).
    public func append(_ samples: UnsafeBufferPointer<Float>, time: TimeInterval) -> [AnalysisFrame] {
        let n = FFTAnalyzer.windowSize, hop = FFTAnalyzer.hopSize
        let dt = 1 / analyzer.sampleRate
        var frames: [AnalysisFrame] = []
        for (i, sample) in samples.enumerated() {
            // Dairesel yazım; pencere yalnız kare anında zaman sırasına dizilir.
            buffer[filled % n] = sample
            filled += 1
            sinceLastFrame += 1
            guard filled >= n, sinceLastFrame >= hop else { continue }
            sinceLastFrame = 0
            let sampleTime = time + Double(i) * dt
            frames.append(makeFrame(endingAt: sampleTime))
        }
        return frames
    }

    public func append(_ samples: [Float], time: TimeInterval) -> [AnalysisFrame] {
        samples.withUnsafeBufferPointer { append($0, time: time) }
    }

    private var ordered = [Float](repeating: 0, count: FFTAnalyzer.windowSize)

    private func makeFrame(endingAt lastTime: TimeInterval) -> AnalysisFrame {
        let n = FFTAnalyzer.windowSize
        let start = filled % n
        // Dairesel arabelleği zaman sırasına diz.
        let head = n - start
        buffer.withUnsafeBufferPointer { src in
            ordered.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: src.baseAddress! + start, count: head)
                if start > 0 { (dst.baseAddress! + head).update(from: src.baseAddress!, count: start) }
            }
        }
        let spectrum = ordered.withUnsafeBufferPointer { analyzer.analyze($0) }
        // Pencere merkezi: son örnekten (n/2) örnek önce.
        let center = lastTime - Double(n / 2) / analyzer.sampleRate
        return AnalysisFrame(time: center, rms: spectrum.rms, bands: spectrum.bands, flux: spectrum.flux)
    }

    /// Süreksizlikte (tap yeniden kuruldu, uzun boşluk) pencereyi boşaltır.
    public func reset() {
        filled = 0
        sinceLastFrame = 0
        analyzer.reset()
    }
}
