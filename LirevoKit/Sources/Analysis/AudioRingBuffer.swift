// SPDX-License-Identifier: GPL-3.0-or-later

import CAtomics
import CoreAudio
import Core
import Foundation

/// Tek yazıcılı, tek okuyuculu, kilitsiz ses halka arabelleği (docs/trd.md §4.4, §5).
///
/// Yazıcı **gerçek zamanlı ses iş parçacığıdır** ve yalnız `AudioRingWriter` (ham işaretçiler) üzerinden yazar:
/// bellek ayırma, kilit, Swift concurrency ve referans sayımı yok. Her geri çağırmanın ilk örneğinin indeksi ve
/// host zamanı ayrı bir damga halkasına yazılır; okuyucu örnek → zaman eşlemesini buradan yapar.
/// Okuyucu tek bir kuyruktadır (`read`).
public final class AudioRingBuffer: @unchecked Sendable {
    public let capacity: Int
    public let stampCapacity: Int
    public let sampleRate: Double

    let samples: UnsafeMutablePointer<Float>
    let written: UnsafeMutablePointer<lirevo_atomic_u64>
    let stampFrames: UnsafeMutablePointer<UInt64>
    let stampHosts: UnsafeMutablePointer<UInt64>
    let stampCount: UnsafeMutablePointer<lirevo_atomic_u64>
    let callbacks: UnsafeMutablePointer<lirevo_atomic_u64>
    let unsupported: UnsafeMutablePointer<lirevo_atomic_u64>

    // Okuyucu durumu (yalnız okuyucu kuyruğunda).
    private var readIndex: UInt64 = 0
    private var stampRead: UInt64 = 0
    private var anchor: (frame: UInt64, host: UInt64)?
    private var expectedNextTime: TimeInterval?
    public private(set) var overruns = 0

    /// - Parameter capacitySeconds: Okuyucu bu kadar gecikirse en eski örnekler düşer (taşma).
    public init(sampleRate: Double = 48_000, capacitySeconds: Double = 2.5) {
        self.sampleRate = sampleRate
        var cap = 1
        while Double(cap) < capacitySeconds * sampleRate { cap <<= 1 }
        capacity = cap
        stampCapacity = 4096
        samples = .allocate(capacity: cap)
        samples.initialize(repeating: 0, count: cap)
        stampFrames = .allocate(capacity: stampCapacity)
        stampFrames.initialize(repeating: 0, count: stampCapacity)
        stampHosts = .allocate(capacity: stampCapacity)
        stampHosts.initialize(repeating: 0, count: stampCapacity)
        written = .allocate(capacity: 1)
        stampCount = .allocate(capacity: 1)
        callbacks = .allocate(capacity: 1)
        unsupported = .allocate(capacity: 1)
        for counter in [written, stampCount, callbacks, unsupported] { lirevo_atomic_u64_init(counter, 0) }
    }

    deinit {
        samples.deallocate()
        stampFrames.deallocate()
        stampHosts.deallocate()
        written.deallocate()
        stampCount.deallocate()
        callbacks.deallocate()
        unsupported.deallocate()
    }

    /// Gerçek zamanlı iş parçacığına verilecek yazıcı. Arabellek yaşadığı sürece geçerlidir.
    public var writer: AudioRingWriter {
        AudioRingWriter(
            samples: samples, mask: UInt64(capacity - 1), written: written, stampFrames: stampFrames,
            stampHosts: stampHosts, stampMask: UInt64(stampCapacity - 1), stampCount: stampCount,
            callbacks: callbacks, unsupported: unsupported)
    }

    public var callbackCount: UInt64 { lirevo_atomic_u64_load_acquire(callbacks) }
    public var unsupportedBufferCount: UInt64 { lirevo_atomic_u64_load_acquire(unsupported) }
    public var totalWritten: UInt64 { lirevo_atomic_u64_load_acquire(written) }

    public struct Chunk: Equatable {
        public var count: Int
        /// İlk örneğin host zamanı (saniye, `HostTime` tabanı).
        public var time: TimeInterval
        /// Önceki parçayla arada boşluk ya da sıçrama var (tap durdu/yeniden başladı, taşma).
        public var discontinuity: Bool
        /// Parçadaki en büyük mutlak örnek (sessizlik/izin tespiti için).
        public var peak: Float
    }

    /// Yeni örnekleri `destination`'a kopyalar (en fazla `destination.count`). Okuyucu kuyruğunda çağrılır.
    public func read(into destination: UnsafeMutableBufferPointer<Float>) -> Chunk? {
        let total = lirevo_atomic_u64_load_acquire(written)
        guard total > readIndex else { return nil }
        var discontinuity = false
        if total - readIndex > UInt64(capacity) {
            overruns += 1
            readIndex = total - UInt64(capacity)
            discontinuity = true
        }
        let count = Int(min(total - readIndex, UInt64(destination.count)))
        let mask = UInt64(capacity - 1)
        var peak: Float = 0
        for i in 0..<count {
            let value = samples[Int((readIndex + UInt64(i)) & mask)]
            destination[i] = value
            let magnitude = abs(value)
            if magnitude > peak { peak = magnitude }
        }

        // Zaman: parçanın ilk örneğine kadar olan en son damga.
        let stamps = lirevo_atomic_u64_load_acquire(stampCount)
        if stamps - stampRead > UInt64(stampCapacity) { stampRead = stamps - UInt64(stampCapacity) }
        while stampRead < stamps {
            let slot = Int(stampRead & UInt64(stampCapacity - 1))
            guard stampFrames[slot] <= readIndex else { break }
            anchor = (stampFrames[slot], stampHosts[slot])
            stampRead += 1
        }
        let time: TimeInterval
        if let anchor {
            time = HostTime.seconds(from: 0, to: anchor.host) + Double(readIndex - anchor.frame) / sampleRate
        } else {
            time = HostTime.seconds(from: 0, to: HostTime.now())
        }
        if let expected = expectedNextTime, abs(time - expected) > 0.05 { discontinuity = true }
        expectedNextTime = time + Double(count) / sampleRate
        readIndex += UInt64(count)
        return Chunk(count: count, time: time, discontinuity: discontinuity, peak: peak)
    }

    /// Okuyucuyu yazıcının şimdiki konumuna taşır (birikmiş eski veriyi atar).
    public func skipToNewest() {
        readIndex = lirevo_atomic_u64_load_acquire(written)
        stampRead = lirevo_atomic_u64_load_acquire(stampCount)
        expectedNextTime = nil
    }
}

/// Gerçek zamanlı geri çağırmada kullanılan yazıcı: yalnız ham işaretçiler ve atomikler.
public struct AudioRingWriter: @unchecked Sendable {
    let samples: UnsafeMutablePointer<Float>
    let mask: UInt64
    let written: UnsafeMutablePointer<lirevo_atomic_u64>
    let stampFrames: UnsafeMutablePointer<UInt64>
    let stampHosts: UnsafeMutablePointer<UInt64>
    let stampMask: UInt64
    let stampCount: UnsafeMutablePointer<lirevo_atomic_u64>
    let callbacks: UnsafeMutablePointer<lirevo_atomic_u64>
    let unsupported: UnsafeMutablePointer<lirevo_atomic_u64>

    /// Tampon listesini (float, taramalı ya da taramasız) mono'ya indirip yazar. Ayırma ve kilit yok.
    @inline(__always)
    public func write(_ list: UnsafePointer<AudioBufferList>, hostTime: UInt64, isFloat: Bool) {
        _ = lirevo_atomic_u64_fetch_add_acq_rel(callbacks, 1)
        guard isFloat else {
            _ = lirevo_atomic_u64_fetch_add_acq_rel(unsupported, 1)
            return
        }
        // Tampon listesi doğrudan işaretçi aritmetiğiyle okunur: `UnsafeMutableAudioBufferListPointer` modül dışı
        // çağrılar (metaveri erişimcisi, `read` eşyordamı) içerir; gerçek zamanlı yolda hiç dış çağrı olmasın.
        let bufferCount = Int(list.pointee.mNumberBuffers)
        guard bufferCount > 0 else { return }
        let buffers = UnsafeRawPointer(list)
            .advanced(by: MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers)!)
            .assumingMemoryBound(to: AudioBuffer.self)
        guard let first = buffers[0].mData else { return }
        var index = lirevo_atomic_u64_load_relaxed(written)
        stamp(frame: index, hostTime: hostTime)
        if bufferCount == 1 {
            let channels = max(1, Int(buffers[0].mNumberChannels))
            let frames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let source = first.assumingMemoryBound(to: Float.self)
            let scale = 1 / Float(channels)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += source[frame * channels + channel] }
                samples[Int(index & mask)] = sum * scale
                index += 1
            }
        } else {
            let frames = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
            let scale = 1 / Float(bufferCount)
            for frame in 0..<frames {
                var sum: Float = 0
                for b in 0..<bufferCount {
                    if let data = buffers[b].mData { sum += data.assumingMemoryBound(to: Float.self)[frame] }
                }
                samples[Int(index & mask)] = sum * scale
                index += 1
            }
        }
        lirevo_atomic_u64_store_release(written, index)
    }

    /// Mono örnekleri doğrudan yazar (testler ve sahte kaynaklar).
    @inline(__always)
    public func write(mono source: UnsafePointer<Float>, count: Int, hostTime: UInt64) {
        _ = lirevo_atomic_u64_fetch_add_acq_rel(callbacks, 1)
        var index = lirevo_atomic_u64_load_relaxed(written)
        stamp(frame: index, hostTime: hostTime)
        for i in 0..<count {
            samples[Int(index & mask)] = source[i]
            index += 1
        }
        lirevo_atomic_u64_store_release(written, index)
    }

    @inline(__always)
    private func stamp(frame: UInt64, hostTime: UInt64) {
        let n = lirevo_atomic_u64_load_relaxed(stampCount)
        let slot = Int(n & stampMask)
        stampFrames[slot] = frame
        stampHosts[slot] = hostTime
        lirevo_atomic_u64_store_release(stampCount, n + 1)
    }
}
