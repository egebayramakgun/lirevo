// SPDX-License-Identifier: GPL-3.0-or-later

import CoreAudio
import Core
import Foundation
import os
import Testing
@testable import Analysis

@Suite struct AudioRingBufferTests {
    private func host(_ seconds: Double) -> UInt64 { HostTime.ticks(seconds) }

    @Test func readsSamplesWithTimestamps() {
        let ring = AudioRingBuffer(capacitySeconds: 0.1)
        let writer = ring.writer
        let a: [Float] = (0..<512).map { Float($0) }
        let b: [Float] = (0..<512).map { Float(1000 + $0) }
        a.withUnsafeBufferPointer { writer.write(mono: $0.baseAddress!, count: 512, hostTime: host(10)) }
        b.withUnsafeBufferPointer { writer.write(mono: $0.baseAddress!, count: 512, hostTime: host(10 + 512.0 / 48_000)) }

        let out = UnsafeMutableBufferPointer<Float>.allocate(capacity: 700)
        defer { out.deallocate() }
        let first = ring.read(into: out)!
        #expect(first.count == 700 && !first.discontinuity)
        #expect(abs(first.time - 10) < 1e-6)
        #expect(out[0] == 0 && out[511] == 511 && out[512] == 1000 && out[699] == 1187)
        #expect(first.peak == 1187)
        let second = ring.read(into: out)!
        #expect(second.count == 324 && !second.discontinuity)
        #expect(abs(second.time - (10 + 700.0 / 48_000)) < 1e-6)
        #expect(ring.read(into: out) == nil)
        #expect(ring.callbackCount == 2)
    }

    @Test func overrunDropsOldestAndFlagsDiscontinuity() {
        let ring = AudioRingBuffer(capacitySeconds: 0.01)   // 512 örneğe yuvarlanır
        #expect(ring.capacity == 512)
        let block = [Float](repeating: 0.5, count: 256)
        for i in 0..<5 {
            block.withUnsafeBufferPointer { ring.writer.write(mono: $0.baseAddress!, count: 256, hostTime: host(Double(i) * 256 / 48_000)) }
        }
        let out = UnsafeMutableBufferPointer<Float>.allocate(capacity: 4096)
        defer { out.deallocate() }
        let chunk = ring.read(into: out)!
        #expect(chunk.count == 512 && chunk.discontinuity && ring.overruns == 1)
    }

    @Test func timeJumpIsADiscontinuity() {
        let ring = AudioRingBuffer()
        let block = [Float](repeating: 0.1, count: 512)
        let out = UnsafeMutableBufferPointer<Float>.allocate(capacity: 4096)
        defer { out.deallocate() }
        block.withUnsafeBufferPointer { ring.writer.write(mono: $0.baseAddress!, count: 512, hostTime: host(1)) }
        #expect(ring.read(into: out)?.discontinuity == false)
        // Hiç ses çalınmayan 2 sn'lik aradan sonra (tap geri çağırma üretmedi) yeni ses.
        block.withUnsafeBufferPointer { ring.writer.write(mono: $0.baseAddress!, count: 512, hostTime: host(3)) }
        #expect(ring.read(into: out)?.discontinuity == true)
    }

    @Test func mixesInterleavedAndPlanarStereoToMono() {
        let ring = AudioRingBuffer()
        let out = UnsafeMutableBufferPointer<Float>.allocate(capacity: 16)
        defer { out.deallocate() }
        // Taramalı: L=1, R=0 → 0,5
        var interleaved: [Float] = [1, 0, 1, 0, 1, 0, 1, 0]
        interleaved.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            ring.writer.write(&list, hostTime: 1, isFloat: true)
        }
        #expect(ring.read(into: out)?.count == 4)
        #expect(Array(out[0..<4]) == [0.5, 0.5, 0.5, 0.5])

        // Taramasız: iki tampon, L=0,2, R=0,6 → 0,4
        var left: [Float] = [0.2, 0.2], right: [Float] = [0.6, 0.6]
        left.withUnsafeMutableBytes { l in
            right.withUnsafeMutableBytes { r in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(list.unsafeMutablePointer) }
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(l.count), mData: l.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(r.count), mData: r.baseAddress)
                ring.writer.write(list.unsafePointer, hostTime: 2, isFloat: true)
            }
        }
        #expect(ring.read(into: out)?.count == 2)
        #expect(abs(out[0] - 0.4) < 1e-6 && abs(out[1] - 0.4) < 1e-6)
    }

    @Test func nonFloatBuffersAreCountedNotWritten() {
        let ring = AudioRingBuffer()
        var data: [Int16] = [1, 2, 3, 4]
        data.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            ring.writer.write(&list, hostTime: 1, isFloat: false)
        }
        #expect(ring.unsupportedBufferCount == 1 && ring.totalWritten == 0)
    }
}

/// IOProc yerine geçen sahte kaynak: ayrı bir iş parçacığında sentetik sesi gerçek zamandan hızlı, örnek-doğru
/// zaman damgalarıyla aynı yazıcıya yazar.
final class FakeCaptureSource: AudioCaptureSource, @unchecked Sendable {
    let samples: [Float]
    let speed: Double
    let failStart: OSAllocatedUnfairLock<Bool>
    let starts = OSAllocatedUnfairLock(initialState: 0)
    let stops = OSAllocatedUnfairLock(initialState: 0)
    private let running = OSAllocatedUnfairLock(initialState: false)
    private var thread: Thread?
    private var finished: DispatchSemaphore?

    init(samples: [Float], speed: Double = 10, failStart: Bool = false) {
        self.samples = samples
        self.speed = speed
        self.failStart = OSAllocatedUnfairLock(initialState: failStart)
    }

    func start(writer: AudioRingWriter) throws {
        if failStart.withLock({ $0 }) { throw AudioTapError.createTap(-1) }
        starts.withLock { $0 += 1 }
        running.withLock { $0 = true }
        let samples = samples, speed = speed, running = running
        let origin = HostTime.now()
        let finished = DispatchSemaphore(value: 0)
        self.finished = finished
        let thread = Thread {
            defer { finished.signal() }
            var index = 0
            while index < samples.count, running.withLock({ $0 }) {
                let count = min(512, samples.count - index)
                samples.withUnsafeBufferPointer { buffer in
                    writer.write(mono: buffer.baseAddress! + index, count: count,
                                 hostTime: HostTime.adding(Double(index) / 48_000, to: origin))
                }
                index += count
                Thread.sleep(forTimeInterval: 512 / 48_000 / speed)
            }
        }
        thread.start()
        self.thread = thread
    }

    /// Gerçek `AudioDeviceStop` gibi: yazan iş parçacığı bitene kadar bekler (sonra halka arabellek serbest kalabilir).
    func stop() {
        running.withLock { $0 = false }
        stops.withLock { $0 += 1 }
        if let finished {
            _ = finished.wait(timeout: .now() + 2)
            self.finished = nil
        }
    }
}

@Suite struct AudioAnalysisServiceTests {
    private func waitUntil(_ timeout: Double = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }

    @Test func publishesFramesWithBeatsFromCapturedAudio() async {
        let bus = EventBus()
        let frames = bus.subscribe(to: AnalysisFrame.self, bufferLimit: 4096)
        let (samples, _) = Metronome.render(bpm: 120, seconds: 8, background: .none)
        let source = FakeCaptureSource(samples: samples, speed: 4)
        let service = AudioAnalysisService(eventBus: bus, source: source, enabled: true)
        service.setActive(true)
        #expect(service.isRunning)

        var received: [AnalysisFrame] = []
        for await frame in frames {
            received.append(frame)
            if received.count >= 700 { break }
        }
        #expect(received.count >= 700)
        #expect(received.contains { $0.beat })
        #expect(abs((received.last?.tempoBPM ?? 0) - 120) <= 2)
        // Zaman damgaları artan ve ~10,7 ms aralıklı.
        let steps = zip(received.dropFirst(), received).map { $0.time - $1.time }
        #expect(steps.allSatisfy { abs($0 - 512.0 / 48_000) < 1e-4 })
        #expect(service.health == .ok)
        service.setActive(false)
        #expect(!service.isRunning)
        #expect(source.stops.withLock { $0 } >= 1)
    }

    @Test func doesNothingUntilEnabled() async {
        let bus = EventBus()
        let source = FakeCaptureSource(samples: [Float](repeating: 0.1, count: 48_000))
        let service = AudioAnalysisService(eventBus: bus, source: source, enabled: false)
        service.setActive(true)
        #expect(!service.isRunning)
        #expect(source.starts.withLock { $0 } == 0)
        #expect(service.health == .unavailable(reason: AudioAnalysisService.HealthReason.notRequested))

        service.setEnabled(true)
        #expect(service.isRunning)
        #expect(service.health == .ok)
        service.setEnabled(false)
        #expect(!service.isRunning)
    }

    @Test func digitalSilenceWhilePlayingDegradesThenRecovers() async {
        let bus = EventBus()
        let zeros = [Float](repeating: 0, count: Int(4 * 48_000.0))
        let (music, _) = Metronome.render(bpm: 100, seconds: 2, background: .noise)
        let source = FakeCaptureSource(samples: zeros + music, speed: 8)
        // Durum yoklanmaz, olaylar dinlenir: yük altında sessiz ve sesli kısım tek okumada işlenebilir ve
        // `degraded` yalnız milisaniyeler sürebilir.
        let changes = bus.subscribe(to: HealthChanged.self, bufferLimit: 64)
        let service = AudioAnalysisService(eventBus: bus, source: source, enabled: true)
        service.setActive(true)
        var states: [HealthState] = []
        let deadline = Date().addingTimeInterval(8)
        for await change in changes where change.subsystem == .systemAudio {
            states.append(change.state)
            if states.last == .ok, states.contains(.degraded(reason: AudioAnalysisService.HealthReason.silent)) { break }
            if Date() > deadline { break }
        }
        #expect(states == [.degraded(reason: AudioAnalysisService.HealthReason.silent), .ok], "\(states)")
        service.setActive(false)
    }

    @Test func stoppingPlaybackClearsSilenceWarning() async {
        let bus = EventBus()
        let source = FakeCaptureSource(samples: [Float](repeating: 0, count: Int(20 * 48_000.0)), speed: 4)
        let service = AudioAnalysisService(eventBus: bus, source: source, enabled: true)
        service.setActive(true)
        #expect(await waitUntil { service.health == .degraded(reason: AudioAnalysisService.HealthReason.silent) })
        service.setActive(false)
        #expect(await waitUntil { service.health == .ok })
    }

    @Test func requestAccessProbesBrieflyWithoutPlayback() async {
        let bus = EventBus()
        let source = FakeCaptureSource(samples: [Float](repeating: 0, count: 48_000), speed: 1)
        let service = AudioAnalysisService(eventBus: bus, source: source, enabled: false)
        service.requestAccess(probe: 0.3)
        #expect(service.isRunning)
        #expect(service.health == .ok)
        #expect(await waitUntil(2) { !service.isRunning })
        // Deneme sırasındaki sessizlik uyarı üretmez (müzik çalmıyor).
        #expect(service.health == .ok)
        #expect(source.starts.withLock { $0 } == 1)
    }

    @Test func tapFailureIsReportedAndRetriedOnNextActivation() async {
        let bus = EventBus()
        let source = FakeCaptureSource(samples: [Float](repeating: 0.1, count: 4800), failStart: true)
        let service = AudioAnalysisService(eventBus: bus, source: source, enabled: true)
        service.setActive(true)
        #expect(!service.isRunning)
        #expect(service.health == .unavailable(reason: AudioAnalysisService.HealthReason.tapFailed))
        service.setActive(false)
        source.failStart.withLock { $0 = false }
        service.setActive(true)
        #expect(service.isRunning)
        #expect(service.health == .ok)
        service.setActive(false)
    }
}
