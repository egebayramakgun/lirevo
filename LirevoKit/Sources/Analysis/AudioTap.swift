// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import CoreAudio
import Foundation
import os

/// Ses örneklerini halka arabelleğe yazan kaynak. Gerçeği `AudioTapSession`; testlerde sahte kaynak.
public protocol AudioCaptureSource: AnyObject, Sendable {
    /// Yakalamayı başlatır; örnekler `writer` ile yazılır. Hata fırlatabilir (tap kurulamadı).
    func start(writer: AudioRingWriter) throws
    /// Yakalamayı durdurur ve kaynakları bırakır. Tekrar çağrılması zararsızdır.
    func stop()
}

public enum AudioTapError: Error, Equatable {
    case createTap(OSStatus)
    case createAggregate(OSStatus)
    case createIOProc(OSStatus)
    case start(OSStatus)

    public var status: OSStatus {
        switch self {
        case let .createTap(s), let .createAggregate(s), let .createIOProc(s), let .start(s): s
        }
    }
}

/// Global sistem sesi tap'i (docs/trd.md §4.4, ölçümler docs/spikes/S1.md):
/// `CATapDescription(stereoGlobalTapButExcludeProcesses: [])` + özel aggregate device (tap + varsayılan çıkış ana alt
/// aygıt) + `AudioDeviceCreateIOProcIDWithBlock` (kuyruk `nil`: HAL gerçek zamanlı iş parçacığı).
///
/// IOProc yalnız `AudioRingWriter.write` çağırır (ayırma/kilit yok). İzin reddedilmişse kurulum başarılı olur ama
/// örnekler tam sıfırdır; bu, `AudioAnalysisService`'te sessizlik olarak tespit edilir.
public final class AudioTapSession: AudioCaptureSource, @unchecked Sendable {
    private let lock = NSLock()
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let logger = Log.logger(.audio)

    public init() {}

    deinit { stop() }

    public func start(writer: AudioRingWriter) throws {
        if FaultInjection.isActive(.noAudioTap) { throw AudioTapError.createTap(-1) }
        lock.lock(); defer { lock.unlock() }
        stopLocked()

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "System audio analysis"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw AudioTapError.createTap(status) }
        tap = tapID

        let isFloat = Self.isFloatFormat(tapID)
        var configuration: [String: Any] = [
            kAudioAggregateDeviceNameKey: "System audio analysis",
            kAudioAggregateDeviceUIDKey: "\(Bundle.main.bundleIdentifier ?? "app").tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
            ],
        ]
        if let output = Self.defaultOutputDeviceUID() {
            configuration[kAudioAggregateDeviceMainSubDeviceKey] = output
            configuration[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
        }
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregateID)
        guard status == noErr else {
            stopLocked()
            throw AudioTapError.createAggregate(status)
        }
        aggregate = aggregateID

        var proc: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, nil) { _, input, inputTime, _, _ in
            // Gerçek zamanlı iş parçacığı: yalnız ham işaretçilere yazılır.
            writer.write(input, hostTime: inputTime.pointee.mHostTime, isFloat: isFloat)
        }
        guard status == noErr, let proc else {
            stopLocked()
            throw AudioTapError.createIOProc(status)
        }
        procID = proc
        status = AudioDeviceStart(aggregateID, proc)
        guard status == noErr else {
            stopLocked()
            throw AudioTapError.start(status)
        }
        logger.info("Sistem sesi tap'i başladı (float: \(isFloat, privacy: .public))")
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        if let procID {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
            self.procID = nil
        }
        if aggregate != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
            logger.info("Sistem sesi tap'i durdu")
        }
    }

    // MARK: Core Audio yardımcıları

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultOutputDeviceUID() -> String? {
        var addr = address(kAudioHardwarePropertyDefaultSystemOutputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr
        else { return nil }
        var uidAddress = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &uidAddress, 0, nil, &uidSize, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    static func isFloatFormat(_ tap: AudioObjectID) -> Bool {
        var addr = address(kAudioTapPropertyFormat)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &format) == noErr else { return true }
        return format.mFormatID == kAudioFormatLinearPCM && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    }
}

/// Varsayılan çıkış aygıtı değişimini bildirir (kulaklık takma vb.); tap yeniden kurulur (docs/trd.md §4.4).
public final class DefaultOutputObserver: @unchecked Sendable {
    private var address = AudioTapSession.address(kAudioHardwarePropertyDefaultOutputDevice)
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    public init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.queue = queue
        block = { _, _ in onChange() }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
    }

    deinit {
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
    }
}
