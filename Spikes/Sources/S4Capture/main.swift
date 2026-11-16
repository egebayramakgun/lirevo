// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S4 kayıt aracı (docs/spikes/S4.md).
// Spotify çalarken sistem sesinden yalnız onset özelliklerini (spektral akı, RMS, 8 bant enerjisi)
// ve oynatıcı konumunu kaydeder. Ses diske yazılmaz; özellikler sesi geri üretmeye yetmez.
// Hizalama ve değerlendirme çevrimdışı: S4Align.
//
// Kullanım: S4Capture.app --args --out-dir ~/Desktop/S4 [--duration 2700]

import Accelerate
import AppKit
import CoreAudio
import SpikeAtomics
import SpikeSupport

// MARK: - Core Audio (S1'de ölçülen kurulum)

func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

func defaultOutputDeviceUID() -> String? {
    var address = propertyAddress(kAudioHardwarePropertyDefaultSystemOutputDevice)
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
    else { return nil }
    var uidAddress = propertyAddress(kAudioDevicePropertyDeviceUID)
    var uid: Unmanaged<CFString>?
    var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, &uid) == noErr, let uid else { return nil }
    return uid.takeRetainedValue() as String
}

/// IOProc ile tüketici arasında önceden ayrılmış bellek. Geri çağırma başına (ilk kare indeksi, host zamanı)
/// çifti ayrı küçük bir halkaya yazılır; tüketici kare → zaman eşlemesini buradan yapar.
final class Shared: @unchecked Sendable {
    let capacity = 1 << 19
    let ring: UnsafeMutablePointer<Float>
    let written = UnsafeMutablePointer<spike_atomic_u64>.allocate(capacity: 1)
    let stampCapacity = 4096
    let stampFrames: UnsafeMutablePointer<UInt64>
    let stampHost: UnsafeMutablePointer<UInt64>
    let stamps = UnsafeMutablePointer<spike_atomic_u64>.allocate(capacity: 1)

    init() {
        ring = .allocate(capacity: capacity); ring.initialize(repeating: 0, count: capacity)
        stampFrames = .allocate(capacity: stampCapacity); stampFrames.initialize(repeating: 0, count: stampCapacity)
        stampHost = .allocate(capacity: stampCapacity); stampHost.initialize(repeating: 0, count: stampCapacity)
        spike_u64_init(written, 0); spike_u64_init(stamps, 0)
    }
}

let shared = Shared()
enum HostClock {
    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()
}
func hostSeconds(_ host: UInt64) -> Double { Double(host) * HostClock.secondsPerTick }

func startTap() -> Bool {
    let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
    description.name = "Lirevo S4 spike"
    description.isPrivate = true
    description.muteBehavior = .unmuted
    var tap = AudioObjectID(kAudioObjectUnknown)
    guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { log("!! tap oluşturulamadı"); return false }
    var aggregate: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Lirevo S4 Tap",
        kAudioAggregateDeviceUIDKey: "app.lirevo.spikes.s4.\(UUID().uuidString)",
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
    ]
    if let outputUID = defaultOutputDeviceUID() {
        aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
        aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
    }
    var device = AudioObjectID(kAudioObjectUnknown)
    guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device) == noErr else { log("!! aggregate yok"); return false }

    let s = shared
    var procID: AudioDeviceIOProcID?
    let status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, inputData, inputTime, _, _ in
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let first = buffers.first, let data = first.mData else { return }
        var index = Int(spike_u64_load(s.written))
        // Zaman damgası: bu tamponun ilk karesi.
        let n = Int(spike_u64_load(s.stamps))
        s.stampFrames[n % s.stampCapacity] = UInt64(index)
        s.stampHost[n % s.stampCapacity] = inputTime.pointee.mHostTime
        spike_u64_store(s.stamps, UInt64(n + 1))
        if buffers.count == 1 {
            let ch = max(1, Int(first.mNumberChannels))
            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * ch)
            let samples = data.assumingMemoryBound(to: Float.self)
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<ch { sum += samples[f * ch + c] }
                s.ring[index & (s.capacity - 1)] = sum / Float(ch)
                index += 1
            }
        } else {
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            for f in 0..<frames {
                var sum: Float = 0
                for b in buffers { if let d = b.mData { sum += d.assumingMemoryBound(to: Float.self)[f] } }
                s.ring[index & (s.capacity - 1)] = sum / Float(buffers.count)
                index += 1
            }
        }
        spike_u64_store(s.written, UInt64(index))
    }
    guard status == noErr, let procID, AudioDeviceStart(device, procID) == noErr else { log("!! IOProc başlatılamadı"); return false }
    return true
}

// MARK: - Özellik çıkarımı (FFT 2048, hop 512, Hann; trd.md §4.4)

let fftSize = 2048, hop = 512, sampleRate = 48_000.0
let bandEdges: [Double] = [30, 150, 300, 600, 1200, 2400, 3400, 6000, 16000]   // 8 bant
let vocalBand = (300.0, 3400.0)

struct FeatureFrame {
    var time: Double          // host saniyesi (pencere merkezi)
    var fluxVocal: Float
    var fluxFull: Float
    var rms: Float
    var bands: [Float]        // log enerji, 8 bant
}

final class Extractor: @unchecked Sendable {
    let setup = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))!
    var window = [Float](repeating: 0, count: fftSize)
    var frame = [Float](repeating: 0, count: fftSize)
    var real = [Float](repeating: 0, count: fftSize / 2)
    var imag = [Float](repeating: 0, count: fftSize / 2)
    var mags = [Float](repeating: 0, count: fftSize / 2)
    var previous = [Float](repeating: 0, count: fftSize / 2)
    var nextStart = 0
    var frames: [FeatureFrame] = []
    var stampFrames: [UInt64] = []
    var stampHost: [UInt64] = []
    var readStamps = 0
    var lost = 0

    init() { vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM)) }

    func bin(_ hz: Double) -> Int { min(fftSize / 2 - 1, max(1, Int(hz * Double(fftSize) / sampleRate))) }

    /// Kare indeksini host zamanına çevirir (en yakın önceki damga + örnekleme hızı).
    func time(ofFrame f: Int) -> Double? {
        var lo = 0, hi = stampFrames.count - 1
        guard hi >= 0, UInt64(f) >= stampFrames[0] else { return nil }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if stampFrames[mid] <= UInt64(f) { lo = mid } else { hi = mid - 1 }
        }
        return hostSeconds(stampHost[lo]) + Double(f - Int(stampFrames[lo])) / sampleRate
    }

    func poll() {
        let total = Int(spike_u64_load(shared.written))
        let stamps = Int(spike_u64_load(shared.stamps))
        if stamps - readStamps > shared.stampCapacity { lost += stamps - readStamps - shared.stampCapacity; readStamps = stamps - shared.stampCapacity }
        while readStamps < stamps {
            stampFrames.append(shared.stampFrames[readStamps % shared.stampCapacity])
            stampHost.append(shared.stampHost[readStamps % shared.stampCapacity])
            readStamps += 1
        }
        if total - nextStart > shared.capacity - fftSize { lost += 1; nextStart = total - fftSize }
        while nextStart + fftSize <= total {
            for i in 0..<fftSize { frame[i] = shared.ring[(nextStart + i) & (shared.capacity - 1)] * window[i] }
            var rms: Float = 0
            vDSP_rmsqv(frame, 1, &rms, vDSP_Length(fftSize))
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    frame.withUnsafeBufferPointer { f in
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, 11, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(fftSize / 2))
                }
            }
            // Log sıkıştırma: log(1 + 100·|X|)
            for i in 0..<mags.count { mags[i] = log1p(100 * mags[i] / Float(fftSize)) }
            var fluxV: Float = 0, fluxF: Float = 0
            let v0 = bin(vocalBand.0), v1 = bin(vocalBand.1), f0 = bin(30), f1 = bin(16000)
            for i in f0...f1 {
                let d = max(0, mags[i] - previous[i])
                fluxF += d
                if i >= v0 && i <= v1 { fluxV += d }
            }
            var bands: [Float] = []
            for b in 0..<(bandEdges.count - 1) {
                let a = bin(bandEdges[b]), z = bin(bandEdges[b + 1])
                var sum: Float = 0
                for i in a..<max(a + 1, z) { sum += mags[i] }
                bands.append(sum / Float(max(1, z - a)))
            }
            swap(&previous, &mags)
            if let t = time(ofFrame: nextStart + fftSize / 2) {
                frames.append(FeatureFrame(time: t, fluxVocal: fluxV, fluxFull: fluxF, rms: rms, bands: bands))
            }
            nextStart += hop
        }
    }
}

// MARK: - Spotify konumu

struct PositionSample: Codable { var t: Double; var position: Double; var playing: Bool; var trackID: String }
struct TrackInfo: Codable { var id: String; var name: String; var artist: String; var album: String; var durationMs: Double }

let snapshotSource = """
tell application id "com.spotify.client"
  set t to current track
  return {player position, (player state as string), id of t, name of t, artist of t, album of t, duration of t}
end tell
"""

final class Poller: @unchecked Sendable {
    let script = NSAppleScript(source: snapshotSource)!
    var samples: [PositionSample] = []
    var tracks: [String: TrackInfo] = [:]
    var errors: [Int: Int] = [:]

    func poll(lock: NSLock) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty else { return }
        var error: NSDictionary?
        let before = now()
        let result = script.executeAndReturnError(&error)
        let after = now()
        lock.lock(); defer { lock.unlock() }
        if let error { errors[(error[NSAppleScript.errorNumber] as? Int) ?? 0, default: 0] += 1; return }
        guard result.numberOfItems == 7 else { return }
        let id = result.atIndex(3)?.stringValue ?? ""
        let sample = PositionSample(
            t: (before + after) / 2, position: result.atIndex(1)?.doubleValue ?? 0,
            playing: result.atIndex(2)?.stringValue == "playing", trackID: id)
        if tracks[id] == nil {
            tracks[id] = TrackInfo(
                id: id, name: result.atIndex(4)?.stringValue ?? "", artist: result.atIndex(5)?.stringValue ?? "",
                album: result.atIndex(6)?.stringValue ?? "", durationMs: result.atIndex(7)?.doubleValue ?? 0)
            log("Parça: \(tracks[id]!.artist) — \(tracks[id]!.name)")
        }
        samples.append(sample)
    }
}

// MARK: - Kayıt

struct Capture: Codable {
    var spike = "M0-S4-capture"
    var environment = EnvironmentInfo.current()
    var featureFile = "features.bin"
    var featureLayout = "kayıt başına: f64 zaman (host sn), f32 fluxVocal, f32 fluxFull, f32 rms, f32×8 bant"
    var hopSeconds = Double(hop) / sampleRate
    var bandEdgesHz = bandEdges
    var frames: Int
    var lostBlocks: Int
    var scriptErrors: [String: Int]
    var tracks: [TrackInfo]
    var positions: [PositionSample]
}

/// Kayıt döngüsü. Hiçbir şey ana aktöre bağlı değildir: özellik çıkarımı ve AppleScript kendi seri
/// kuyruklarında çalışır, paylaşılan veriler kilitle korunur, kaydetme kuyrukları beklemez
/// (AppleScript çağrısı izin istemi açıkken dakikalarca bloklayabilir).
final class Recorder: @unchecked Sendable {
    let extractor = Extractor()
    let poller = Poller()
    let featureLock = NSLock()
    let scriptLock = NSLock()
    let audioQueue = DispatchQueue(label: "s4.features", qos: .userInteractive)
    let scriptQueue = DispatchQueue(label: "s4.script")
    let saveQueue = DispatchQueue(label: "s4.save", qos: .utility)
    let outDir: URL
    let duration: Double
    let start = now()
    var timers: [DispatchSourceTimer] = []

    init(outDir: URL, duration: Double) {
        self.outDir = outDir
        self.duration = duration
    }

    func run() {
        let feature = DispatchSource.makeTimerSource(queue: audioQueue)
        feature.schedule(deadline: .now(), repeating: .milliseconds(20))
        feature.setEventHandler { [self] in featureLock.withLock { extractor.poll() } }

        // AppleScript kilit dışında çalışır; yalnız sonucun eklenmesi kilitlidir (Poller.poll içinde değil, burada).
        let script = DispatchSource.makeTimerSource(queue: scriptQueue)
        script.schedule(deadline: .now(), repeating: .milliseconds(200))
        script.setEventHandler { [self] in poller.poll(lock: scriptLock) }

        let save = DispatchSource.makeTimerSource(queue: saveQueue)
        save.schedule(deadline: .now() + 15, repeating: 15)
        save.setEventHandler { [self] in
            self.save()
            if now() - start >= duration {
                log("Bitti.")
                exit(0)
            }
        }
        timers = [feature, script, save]
        timers.forEach { $0.resume() }
    }

    func save() {
        let (frames, lost) = featureLock.withLock { (extractor.frames, extractor.lost) }
        let (samples, tracks, errors) = scriptLock.withLock { (poller.samples, poller.tracks, poller.errors) }
        var data = Data(capacity: frames.count * 52)
        for f in frames {
            withUnsafeBytes(of: f.time) { data.append(contentsOf: $0) }
            for v in [f.fluxVocal, f.fluxFull, f.rms] + f.bands { withUnsafeBytes(of: v) { data.append(contentsOf: $0) } }
        }
        try? data.write(to: outDir.appending(path: "features.bin"))
        let capture = Capture(
            frames: frames.count, lostBlocks: lost,
            scriptErrors: Dictionary(uniqueKeysWithValues: errors.map { ("\($0.key)", $0.value) }),
            tracks: Array(tracks.values), positions: samples)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(capture).write(to: outDir.appending(path: "capture.json"))

        // Teşhis: akış sürüyor mu, ses var mı, konum geliyor mu?
        let recent = frames.suffix(1400)
        let peak = recent.map(\.rms).max() ?? 0
        let last = samples.last
        log(String(format: "%4.0f sn: %d kare (tap %d örnek), son 15 sn en yüksek RMS %.4f%@, %d konum örneği, %d parça, durum: %@",
                   now() - start, frames.count, Int(spike_u64_load(shared.written)), peak, peak == 0 ? " (SESSİZ: izin veya ses yok)" : "",
                   samples.count, tracks.count,
                   last.map { String(format: "%@ %.1f sn", $0.playing ? "çalıyor" : "duraklatıldı", $0.position) } ?? "konum yok"))
    }
}

let arguments = Arguments()
let duration = arguments.double("--duration", default: 2700)
let outDir = URL(filePath: ((arguments.string("--out-dir") ?? "~/Desktop/S4") as NSString).expandingTildeInPath)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

guard startTap() else { exit(1) }
log("Kayıt başladı: \(outDir.path(percentEncoded: false)), \(Int(duration)) sn sürecek. Spotify'da parçaları sırayla çal.")
// App Nap'i engelle: penceresiz arka plan uygulamasında zamanlayıcılar ve Apple Event'ler birkaç saniye sonra kısılır.
let activity = ProcessInfo.processInfo.beginActivity(
    options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled], reason: "S4 ölçüm kaydı")
let recorder = Recorder(outDir: outDir, duration: duration)
recorder.run()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.run()
_ = activity
