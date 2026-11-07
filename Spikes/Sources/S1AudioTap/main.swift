// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S1: Core Audio process tap spike'ı (macOS 14.2+).
// Soru: Global sistem sesi, ekran kaydı izni olmadan 48 kHz'te halka arabelleğe akıyor mu?
// CPU < %1 mi? İzin istemi nasıl görünüyor, reddedilince ne oluyor?
//
// Çalıştırma (docs/spikes/S1.md):
//   Spikes/bundle.sh S1AudioTap
//   open -W -n --stdout "$(tty)" --stderr "$(tty)" Spikes/build/S1AudioTap.app \
//     --args --duration 60 --out ~/Desktop/S1.json [--cycles 20]
//
// Ses diske yazılmaz; yalnız saniyelik ses seviyesi (RMS) hesaplanır.

import AppKit
import CoreAudio
import Foundation
import SpikeAtomics
import SpikeSupport

// MARK: - Core Audio yardımcıları

func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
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

func tapFormat(_ tap: AudioObjectID) -> AudioStreamBasicDescription? {
    var address = propertyAddress(kAudioTapPropertyFormat)
    var format = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr else { return nil }
    return format
}

func fourCC(_ status: OSStatus) -> String {
    let value = UInt32(bitPattern: status)
    let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return "'\(String(decoding: bytes, as: UTF8.self))' (\(status))"
    }
    return "\(status)"
}

// MARK: - Gerçek zamanlı paylaşılan durum

/// IOProc ile tüketici arasında paylaşılan, önceden ayrılmış bellek. IOProc içinde bellek ayırma,
/// kilit ve Swift concurrency yoktur; yalnız bu işaretçilere yazılır.
final class TapShared: @unchecked Sendable {
    let capacity: Int
    let ring: UnsafeMutablePointer<Float>
    let written = UnsafeMutablePointer<spike_atomic_u64>.allocate(capacity: 1)
    let callbacks = UnsafeMutablePointer<spike_atomic_u64>.allocate(capacity: 1)
    let firstCallbackNanos = UnsafeMutablePointer<spike_atomic_u64>.allocate(capacity: 1)
    let unsupportedBuffers = UnsafeMutablePointer<spike_atomic_u64>.allocate(capacity: 1)

    init(capacity: Int) {
        self.capacity = capacity
        ring = .allocate(capacity: capacity)
        ring.initialize(repeating: 0, count: capacity)
        for counter in [written, callbacks, firstCallbackNanos, unsupportedBuffers] { spike_u64_init(counter, 0) }
    }

    func reset() {
        for counter in [written, callbacks, firstCallbackNanos, unsupportedBuffers] { spike_u64_store(counter, 0) }
    }
}

// MARK: - Tap oturumu

struct TapSession {
    var tap = AudioObjectID(kAudioObjectUnknown)
    var aggregate = AudioObjectID(kAudioObjectUnknown)
    var procID: AudioDeviceIOProcID?
    var format: AudioStreamBasicDescription?
    var createTapStatus: OSStatus = noErr
    var createAggregateStatus: OSStatus = noErr
    var createProcStatus: OSStatus = noErr
    var startStatus: OSStatus = noErr
    var startedAt: Double = 0

    var ok: Bool {
        createTapStatus == noErr && createAggregateStatus == noErr && createProcStatus == noErr && startStatus == noErr
    }
}

func startTap(shared: TapShared) -> TapSession {
    var session = TapSession()
    shared.reset()

    let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
    description.name = "Lirevo S1 spike"
    description.isPrivate = true
    description.muteBehavior = .unmuted
    session.createTapStatus = AudioHardwareCreateProcessTap(description, &session.tap)
    guard session.createTapStatus == noErr else { return session }
    session.format = tapFormat(session.tap)

    var aggregateDescription: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Lirevo S1 Tap",
        kAudioAggregateDeviceUIDKey: "app.lirevo.spikes.s1.\(UUID().uuidString)",
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceIsStackedKey: false,
        kAudioAggregateDeviceTapAutoStartKey: true,
        kAudioAggregateDeviceTapListKey: [
            [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
        ],
    ]
    if let outputUID = defaultOutputDeviceUID() {
        aggregateDescription[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
        aggregateDescription[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
    }
    session.createAggregateStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &session.aggregate)
    guard session.createAggregateStatus == noErr else { return session }

    let format = session.format
    let channels = Int(format?.mChannelsPerFrame ?? 2)
    let isFloat = format.map { $0.mFormatID == kAudioFormatLinearPCM && ($0.mFormatFlags & kAudioFormatFlagIsFloat) != 0 } ?? true
    let capacity = shared.capacity
    let ring = shared.ring
    let written = shared.written
    let callbacks = shared.callbacks
    let firstCallback = shared.firstCallbackNanos
    let unsupported = shared.unsupportedBuffers

    // Gerçek zamanlı geri çağırma (queue = nil → HAL IO iş parçacığı).
    session.createProcStatus = AudioDeviceCreateIOProcIDWithBlock(&session.procID, session.aggregate, nil) {
        _, inputData, _, _, _ in
        if spike_u64_load(firstCallback) == 0 {
            spike_u64_store(firstCallback, clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        }
        _ = spike_u64_add(callbacks, 1)
        guard isFloat else {
            _ = spike_u64_add(unsupported, 1)
            return
        }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let first = buffers.first, let firstData = first.mData else { return }
        var start = Int(spike_u64_load(written))
        let frames: Int
        if buffers.count == 1 {
            // Taramalı (interleaved): tek tampon, N kanal.
            let bufferChannels = max(1, Int(first.mNumberChannels))
            frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * bufferChannels)
            let samples = firstData.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<bufferChannels { sum += samples[frame * bufferChannels + channel] }
                ring[start % capacity] = sum / Float(bufferChannels)
                start += 1
            }
        } else {
            // Taramasız: kanal başına bir tampon.
            frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let count = min(buffers.count, channels)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<count {
                    if let data = buffers[channel].mData {
                        sum += data.assumingMemoryBound(to: Float.self)[frame]
                    }
                }
                ring[start % capacity] = sum / Float(max(1, count))
                start += 1
            }
        }
        spike_u64_store(written, UInt64(start))
    }
    guard session.createProcStatus == noErr, let procID = session.procID else { return session }

    session.startedAt = now()
    session.startStatus = AudioDeviceStart(session.aggregate, procID)
    return session
}

func stopTap(_ session: inout TapSession) {
    if let procID = session.procID {
        AudioDeviceStop(session.aggregate, procID)
        AudioDeviceDestroyIOProcID(session.aggregate, procID)
        session.procID = nil
    }
    if session.aggregate != AudioObjectID(kAudioObjectUnknown) {
        AudioHardwareDestroyAggregateDevice(session.aggregate)
        session.aggregate = AudioObjectID(kAudioObjectUnknown)
    }
    if session.tap != AudioObjectID(kAudioObjectUnknown) {
        AudioHardwareDestroyProcessTap(session.tap)
        session.tap = AudioObjectID(kAudioObjectUnknown)
    }
}

// MARK: - Sonuç

struct FormatResult: Codable {
    var sampleRate: Double
    var channels: UInt32
    var bitsPerChannel: UInt32
    var isFloat: Bool
    var isInterleaved: Bool
}

struct CycleResult: Codable {
    var attempts: Int
    var failures: Int
    var startToFirstCallback: Stats
    var statuses: [String]
}

struct SpikeResult: Codable {
    var spike = "M0-S1"
    var environment = EnvironmentInfo.current()
    var createTapStatus: String
    var createAggregateStatus: String
    var createIOProcStatus: String
    var startStatus: String
    var format: FormatResult?
    var durationSeconds: Double
    var startToFirstCallbackSeconds: Double?
    var callbacks: UInt64
    var callbacksPerSecond: Double
    var framesPerCallback: Double
    var effectiveFramesPerSecond: Double
    var unsupportedBuffers: UInt64
    var overruns: Int
    var secondsMeasured: Int
    var silentSeconds: Int
    var rmsDBFS: Stats
    var cpuPercent: Double
    var cycles: CycleResult?
}

// MARK: - Spike

let arguments = Arguments()
let duration = arguments.double("--duration", default: 60)
let cycles = arguments.int("--cycles", default: 0)
let outputPath = arguments.string("--out")
let shared = TapShared(capacity: 48_000 * 4)

func status(_ value: OSStatus) -> String { value == noErr ? "noErr" : fourCC(value) }

DispatchQueue.global(qos: .userInitiated).async {
    log("M0-S1 başladı: süre \(Int(duration)) sn, döngü testi \(cycles)")
    log("Müzik çalarken izin istemi gelirse izin ver. İlk saniyeler istem nedeniyle sessiz olabilir.")
    let cpu = CPUMeter()
    var session = startTap(shared: shared)
    log("tap: \(status(session.createTapStatus)) aggregate: \(status(session.createAggregateStatus)) ioproc: \(status(session.createProcStatus)) start: \(status(session.startStatus))")

    var format: FormatResult?
    if let f = session.format {
        format = FormatResult(
            sampleRate: f.mSampleRate,
            channels: f.mChannelsPerFrame,
            bitsPerChannel: f.mBitsPerChannel,
            isFloat: (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
            isInterleaved: (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        )
        log(String(format: "format: %.0f Hz, %d kanal, %d bit, float=%@, interleaved=%@",
                   f.mSampleRate, f.mChannelsPerFrame, f.mBitsPerChannel,
                   format!.isFloat ? "evet" : "hayır", format!.isInterleaved ? "evet" : "hayır"))
    }

    // Tüketici: 50 ms'de bir halka arabellekten okur, saniyelik RMS hesaplar.
    let sampleRate = Int(session.format?.mSampleRate ?? 48_000)
    var readIndex = 0
    var overruns = 0
    var bucketSum: Double = 0
    var bucketCount = 0
    var rmsValues: [Double] = []
    var silentSeconds = 0
    let end = now() + duration
    while session.ok && now() < end {
        Thread.sleep(forTimeInterval: 0.05)
        let writeIndex = Int(spike_u64_load(shared.written))
        if writeIndex - readIndex > shared.capacity {
            overruns += 1
            readIndex = writeIndex - shared.capacity
        }
        while readIndex < writeIndex {
            let sample = Double(shared.ring[readIndex % shared.capacity])
            bucketSum += sample * sample
            bucketCount += 1
            readIndex += 1
            if bucketCount == sampleRate {
                let rms = (bucketSum / Double(bucketCount)).squareRoot()
                let dbfs = rms > 0 ? 20 * log10(rms) : -160
                rmsValues.append(dbfs)
                if rms < 1e-5 { silentSeconds += 1 }
                let bar = String(repeating: "█", count: max(0, min(40, Int((dbfs + 60) / 1.5))))
                log(String(format: "saniye %3d  %7.1f dBFS  %@", rmsValues.count, dbfs, bar))
                bucketSum = 0
                bucketCount = 0
            }
        }
    }

    let elapsed = max(0.001, now() - session.startedAt)
    let callbacks = spike_u64_load(shared.callbacks)
    let frames = Double(spike_u64_load(shared.written))
    let first = spike_u64_load(shared.firstCallbackNanos)
    let firstLatency = first == 0 ? nil : Double(first) / 1_000_000_000 - session.startedAt
    let unsupported = spike_u64_load(shared.unsupportedBuffers)
    let cpuPercent = cpu.averagePercent()
    stopTap(&session)

    // İsteğe bağlı: tekrar tekrar aç/kapa (sızıntı, hata, başlama süresi).
    var cycleResult: CycleResult?
    if cycles > 0 {
        log("Aç/kapa döngüsü: \(cycles) kez")
        var latencies: [Double] = []
        var failures = 0
        var statuses: [String] = []
        for index in 1...cycles {
            var cycleSession = startTap(shared: shared)
            if !cycleSession.ok {
                failures += 1
                statuses.append("\(index): tap=\(status(cycleSession.createTapStatus)) agg=\(status(cycleSession.createAggregateStatus)) start=\(status(cycleSession.startStatus))")
            } else {
                let deadline = now() + 1
                while spike_u64_load(shared.firstCallbackNanos) == 0 && now() < deadline { Thread.sleep(forTimeInterval: 0.001) }
                let firstNanos = spike_u64_load(shared.firstCallbackNanos)
                if firstNanos == 0 {
                    failures += 1
                    statuses.append("\(index): 1 sn içinde geri çağırma yok")
                } else {
                    latencies.append(Double(firstNanos) / 1_000_000_000 - cycleSession.startedAt)
                }
            }
            stopTap(&cycleSession)
        }
        cycleResult = CycleResult(attempts: cycles, failures: failures, startToFirstCallback: Stats(latencies), statuses: statuses)
        log("döngü: hata \(failures)/\(cycles), ilk geri çağırma \(Stats(latencies).describeMilliseconds())")
    }

    let result = SpikeResult(
        createTapStatus: status(session.createTapStatus),
        createAggregateStatus: status(session.createAggregateStatus),
        createIOProcStatus: status(session.createProcStatus),
        startStatus: status(session.startStatus),
        format: format,
        durationSeconds: elapsed,
        startToFirstCallbackSeconds: firstLatency,
        callbacks: callbacks,
        callbacksPerSecond: Double(callbacks) / elapsed,
        framesPerCallback: callbacks > 0 ? frames / Double(callbacks) : 0,
        effectiveFramesPerSecond: frames / elapsed,
        unsupportedBuffers: unsupported,
        overruns: overruns,
        secondsMeasured: rmsValues.count,
        silentSeconds: silentSeconds,
        rmsDBFS: Stats(rmsValues),
        cpuPercent: cpuPercent,
        cycles: cycleResult
    )
    log("──────── Özet ────────")
    log(String(format: "geri çağırma: %.1f/sn, %.0f kare/geri çağırma, etkin %.0f kare/sn", result.callbacksPerSecond, result.framesPerCallback, result.effectiveFramesPerSecond))
    log("ilk sese kadar: \(firstLatency.map { String(format: "%.0f ms", $0 * 1000) } ?? "geri çağırma yok")")
    log("sessiz saniye: \(silentSeconds)/\(rmsValues.count), taşma: \(overruns), desteklenmeyen tampon: \(unsupported)")
    log(String(format: "CPU ortalama: %.2f%%", cpuPercent))
    if rmsValues.count > 0 && silentSeconds == rmsValues.count {
        log("!! Tüm saniyeler sessiz. Müzik çalıyor muydu? Çalıyorsa izin reddedilmiş olabilir (macOS reddedilen tap'e sessizlik verir).")
    }
    Report.write(result, to: outputPath)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.run()
