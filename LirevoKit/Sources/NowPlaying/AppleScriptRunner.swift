// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os

/// İşleri tek bir özel iş parçacığında sırayla çalıştırır; çağıran en fazla `timeout` kadar bekler.
///
/// İş iptal edilemez: zaman aşımında çağıran `timedOut` alır, iş arkada biter. Aynı `gate` ile gelen yeni
/// çağrılar o iş bitene kadar kuyruğa girmez, hemen `timedOut` döner (yığılma olmaz).
final class SerialThreadExecutor: Sendable {
    /// Bir çağıranın (ör. bir oynatıcının) aynı anda tek işi olmasını sağlar.
    final class Gate: Sendable {
        private let busy = OSAllocatedUnfairLock(initialState: false)
        init() {}
        fileprivate func claim() -> Bool {
            busy.withLock { isBusy in
                if isBusy { return false }
                isBusy = true
                return true
            }
        }
        fileprivate func release() { busy.withLock { $0 = false } }
    }

    private final class Worker: Thread, @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [@Sendable () -> Void] = []

        func enqueue(_ job: @escaping @Sendable () -> Void) {
            condition.lock()
            jobs.append(job)
            condition.signal()
            condition.unlock()
        }

        override func main() {
            while true {
                condition.lock()
                while jobs.isEmpty { condition.wait() }
                let job = jobs.removeFirst()
                condition.unlock()
                autoreleasepool { job() }
            }
        }
    }

    private let worker: Worker
    private let timerQueue = DispatchQueue(label: "nowplaying.executor.timeout", qos: .userInitiated)

    init(name: String) {
        worker = Worker()
        worker.name = name
        worker.qualityOfService = .userInitiated
        worker.start()
    }

    func run<T: Sendable>(gate: Gate, timeout: TimeInterval, _ job: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            guard gate.claim() else {
                continuation.resume(throwing: NowPlayingError.timedOut)
                return
            }
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func finish(_ result: Result<T, any Error>) {
                let first = resumed.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                if first { continuation.resume(with: result) }
            }
            worker.enqueue {
                let result = Result { try job() }
                gate.release()
                finish(result)
            }
            timerQueue.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(NowPlayingError.timedOut))
            }
        }
    }
}

/// AppleScript'leri **süreç genelinde tek bir özel iş parçacığında**, zaman aşımıyla çalıştırır (docs/trd.md §4.1).
///
/// - `NSAppleScript` derlendiği iş parçacığına bağlıdır (başka iş parçacığında çalıştırılırsa `-1751`
///   errOSAInvalidID) ve aynı anda birden fazla iş parçacığından kullanılamaz. Bu yüzden bütün
///   çalıştırıcılar (Spotify, Müzik) tek bir ortak iş parçacığını paylaşır; GCD seri kuyruğu yetmez.
/// - Derlenmiş script nesneleri yeniden kullanılır (ölçülen çağrı ~30 ms, docs/spikes/S2.md).
/// - Çağıranı (ana iş parçacığı dahil) asla bloklamaz: 750 ms'de `timedOut` döner. Script'ler ayrıca
///   `with timeout of 1 seconds` ile sarılır; yanıt vermeyen oynatıcı ortak iş parçacığını ~1 sn tutar.
/// - Her çalıştırıcının aynı anda tek script'i olur; öncekisi bitmeden gelen çağrı hemen `timedOut` alır
///   (izin istemi açıkken bir çağrı dakikalarca bloklayabilir).
/// - Yanıt bekleyen Apple Event'ler ana olay döngüsünün dönmesini gerektirir (uygulamada `NSApplication`).
final class AppleScriptRunner: Sendable {
    private static let executor = SerialThreadExecutor(name: "nowplaying.applescript")
    /// Derlenmiş script'ler; yalnız ortak iş parçacığında erişilir.
    private static let compiled = OSAllocatedUnfairLock(initialState: [String: NSAppleScriptBox]())

    /// `NSAppleScript` Sendable değildir; yalnız ortak iş parçacığında kullanılır.
    private final class NSAppleScriptBox: @unchecked Sendable {
        let script: NSAppleScript
        init(_ script: NSAppleScript) { self.script = script }
    }

    private let gate = SerialThreadExecutor.Gate()

    init() {}

    /// Script'i çalıştırır ve sonucu `parse` ile (script iş parçacığında) Sendable bir değere çevirir.
    func run<T: Sendable>(
        _ source: String, timeout: TimeInterval = 0.75,
        parse: @escaping @Sendable (NSAppleEventDescriptor) throws -> T
    ) async throws -> T {
        if FaultInjection.isActive(.scriptTimeout) { throw NowPlayingError.timedOut }
        return try await Self.executor.run(gate: gate, timeout: timeout) {
            try parse(try Self.execute(source))
        }
    }

    private static func execute(_ source: String) throws -> NSAppleEventDescriptor {
        let box = try compiled.withLock { cache -> NSAppleScriptBox in
            if let box = cache[source] { return box }
            guard let script = NSAppleScript(source: source) else { throw NowPlayingError.scriptFailed(code: 0) }
            let box = NSAppleScriptBox(script)
            cache[source] = box
            return box
        }
        var error: NSDictionary?
        let descriptor = box.script.executeAndReturnError(&error)
        if let error { throw mapError(code: (error[NSAppleScript.errorNumber] as? Int) ?? 0) }
        return descriptor
    }

    /// AppleScript/Apple Event hata kodlarını alan hatasına çevirir.
    static func mapError(code: Int) -> NowPlayingError {
        switch code {
        case -1743: .permissionDenied          // errAEEventNotPermitted
        case -600, -609: .playerNotRunning     // procNotFound, connectionInvalid
        case -1712: .timedOut                  // errAETimeout (script içindeki `with timeout`)
        default: .scriptFailed(code: code)
        }
    }
}
