// SPDX-License-Identifier: GPL-3.0-or-later
//
// M0-S2: Spotify + Müzik AppleScript spike'ı.
// Soru: Pozisyon interpolasyonla < 50 ms hatayla izlenebiliyor mu? Bildirimler ne zaman ve hangi
// alanlarla geliyor? Parça değişimi ≤ 300 ms'de algılanıyor mu? Oynatıcı istemeden açılıyor mu?
//
// Çalıştırma (docs/spikes/S2.md):
//   Spikes/bundle.sh S2NowPlaying
//   open -W -n --stdout "$(tty)" --stderr "$(tty)" Spikes/build/S2NowPlaying.app \
//     --args --duration 120 --out ~/Desktop/S2.json [--skip-test 3]
//
// Gizlilik: Şarkı adı/sanatçı okunmaz. Parça kimlikleri yalnız "değişti mi" için, özetlenmiş
// (hash) olarak tutulur ve dosyaya yazılmaz.

import AppKit
import Foundation
import os
import ScriptingBridge
import SpikeSupport

// MARK: - Oynatıcı tanımları

struct PlayerSpec: Sendable {
    let key: String
    let bundleID: String
    let notification: String
    /// {konum, durum, parça kimliği} tek gidiş-dönüşte.
    let snapshotScript: String
    let durationScript: String
    let artworkScript: String
    let nextScript: String
    let durationUnit: String
}

let spotify = PlayerSpec(
    key: "spotify",
    bundleID: "com.spotify.client",
    notification: "com.spotify.client.PlaybackStateChanged",
    snapshotScript: #"tell application id "com.spotify.client" to get {player position, (player state as text), (id of current track)}"#,
    durationScript: #"tell application id "com.spotify.client" to get duration of current track"#,
    artworkScript: #"tell application id "com.spotify.client" to get artwork url of current track"#,
    nextScript: #"tell application id "com.spotify.client" to next track"#,
    durationUnit: "ms"
)

let music = PlayerSpec(
    key: "music",
    bundleID: "com.apple.Music",
    notification: "com.apple.Music.playerInfo",
    snapshotScript: #"tell application id "com.apple.Music" to get {player position, (player state as text), (persistent ID of current track)}"#,
    durationScript: #"tell application id "com.apple.Music" to get duration of current track"#,
    artworkScript: #"tell application id "com.apple.Music" to get raw data of artwork 1 of current track"#,
    nextScript: #"tell application id "com.apple.Music" to next track"#,
    durationUnit: "s"
)

func isRunning(_ bundleID: String) -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
}

func isInstalled(_ bundleID: String) -> Bool {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
}

// MARK: - Script çalıştırıcı (ayrı seri kuyruk, docs/trd.md §4.1)

struct ScriptResult {
    var descriptor: NSAppleEventDescriptor?
    var errorNumber: Int?
    var errorMessage: String?
    var start: Double
    var end: Double
    var latency: Double { end - start }
    var mid: Double { (start + end) / 2 }
}

/// Tüm AppleScript/ScriptingBridge çağrıları bu nesnenin kuyruğunda, tek tek çalışır.
final class ScriptRunner: @unchecked Sendable {
    let queue = DispatchQueue(label: "spike.s2.scripts", qos: .userInitiated)
    private var compiled: [String: NSAppleScript] = [:]
    private var bridges: [String: SBApplication] = [:]

    /// Yalnız `queue` üzerinden çağrılır. Oynatıcı çalışmıyorsa hiçbir şey göndermez.
    func run(_ source: String, bundleID: String) -> ScriptResult? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isRunning(bundleID) else { return nil }
        let script: NSAppleScript
        if let cached = compiled[source] {
            script = cached
        } else {
            guard let fresh = NSAppleScript(source: source) else { return nil }
            var compileError: NSDictionary?
            fresh.compileAndReturnError(&compileError)
            compiled[source] = fresh
            script = fresh
        }
        var error: NSDictionary?
        let start = now()
        let descriptor = script.executeAndReturnError(&error)
        let end = now()
        return ScriptResult(
            descriptor: error == nil ? descriptor : nil,
            errorNumber: error?[NSAppleScript.errorNumber] as? Int,
            errorMessage: error?[NSAppleScript.errorMessage] as? String,
            start: start,
            end: end
        )
    }

    /// ScriptingBridge ile yalnız konum (karşılaştırma için).
    func bridgePosition(bundleID: String) -> (position: Double?, latency: Double)? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isRunning(bundleID) else { return nil }
        let app: SBApplication
        if let cached = bridges[bundleID] {
            app = cached
        } else {
            guard let fresh = SBApplication(bundleIdentifier: bundleID) else { return nil }
            bridges[bundleID] = fresh
            app = fresh
        }
        let start = now()
        let value = app.value(forKey: "playerPosition") as? Double
        return (value, now() - start)
    }
}

// MARK: - Ölçüm durumu

struct Sample {
    var mid: Double
    var position: Double
    var state: String
    var trackHash: Int
}

struct NotificationRecord {
    var time: Double
    var keys: [String]
}

struct PlayerRun {
    var spec: PlayerSpec
    var installed: Bool
    var runningAtStart: Bool
    var samples: [Sample] = []
    var fastSamples: [Sample] = []
    var snapshotLatencies: [Double] = []
    var bridgeLatencies: [Double] = []
    var firstCallLatency: Double?
    var errorCounts: [Int: Int] = [:]
    var notifications: [NotificationRecord] = []
    var commandTimes: [Double] = []
    var artworkLatencies: [Double] = []
    var artworkSizes: [Int] = []
    var durationSample: Double?
    var launchesObserved: [Double] = []
    var lastScriptTime: Double?
}

/// Ana iş parçacığı (bildirimler) ile script kuyruğu arasında paylaşılan durum.
final class SharedState: @unchecked Sendable {
    let lock = OSAllocatedUnfairLock()
    var runs: [String: PlayerRun] = [:]
    var resampleRequested: Set<String> = []

    func with<T>(_ body: (SharedState) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }
}

// MARK: - Spike

let arguments = Arguments()
let duration = arguments.double("--duration", default: 120)
let fastSeconds = arguments.double("--fast-seconds", default: 15)
let skipTests = arguments.int("--skip-test", default: 0)
let outputPath = arguments.string("--out")

let shared = SharedState()
let runner = ScriptRunner()
let startTime = now()
let cpu = CPUMeter()

for spec in [spotify, music] {
    shared.runs[spec.key] = PlayerRun(
        spec: spec, installed: isInstalled(spec.bundleID), runningAtStart: isRunning(spec.bundleID)
    )
}

log("M0-S2 başladı: süre \(Int(duration)) sn, hızlı örnekleme \(Int(fastSeconds)) sn, atlama testi \(skipTests)")
for spec in [spotify, music] {
    let run = shared.runs[spec.key]!
    log("\(spec.key): yüklü=\(run.installed) çalışıyor=\(run.runningAtStart)")
}

// Bildirimler: ana iş parçacığında, zaman damgasıyla.
let center = DistributedNotificationCenter.default()
for spec in [spotify, music] {
    center.addObserver(forName: Notification.Name(spec.notification), object: nil, queue: .main) { note in
        let time = now()
        let keys = (note.userInfo?.keys.compactMap { $0 as? String } ?? []).sorted()
        shared.with {
            $0.runs[spec.key]?.notifications.append(NotificationRecord(time: time, keys: keys))
            $0.resampleRequested.insert(spec.key)
        }
        log("bildirim \(spec.key): alanlar=\(keys.joined(separator: ", "))")
    }
}

// Oynatıcı açılışları: spike yanlışlıkla açıyor mu?
NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
) { note in
    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
    let time = now()
    for spec in [spotify, music] where app.bundleIdentifier == spec.bundleID {
        shared.with { $0.runs[spec.key]?.launchesObserved.append(time) }
        log("!! \(spec.key) açıldı (kullanıcı mı, spike mı? rapora bak)")
    }
}

func hashTrack(_ value: String?) -> Int { value?.hashValue ?? 0 }

/// Yalnız script kuyruğunda.
func takeSnapshot(_ spec: PlayerSpec, fast: Bool) {
    guard let result = runner.run(spec.snapshotScript, bundleID: spec.bundleID) else { return }
    let bridge = fast ? nil : runner.bridgePosition(bundleID: spec.bundleID)
    shared.with { state in
        guard var run = state.runs[spec.key] else { return }
        run.lastScriptTime = result.end
        if run.firstCallLatency == nil {
            run.firstCallLatency = result.latency
        } else {
            run.snapshotLatencies.append(result.latency)
        }
        if let bridge { run.bridgeLatencies.append(bridge.latency) }
        if let number = result.errorNumber {
            run.errorCounts[number, default: 0] += 1
        } else if let list = result.descriptor, list.numberOfItems >= 3 {
            let position = list.atIndex(1)?.doubleValue ?? .nan
            let playerState = list.atIndex(2)?.stringValue ?? "?"
            let track = hashTrack(list.atIndex(3)?.stringValue)
            let sample = Sample(mid: result.mid, position: position, state: playerState, trackHash: track)
            let previousTrack = (run.samples.last ?? run.fastSamples.last)?.trackHash
            if fast { run.fastSamples.append(sample) } else { run.samples.append(sample) }
            state.runs[spec.key] = run
            if previousTrack != nil, previousTrack != track {
                log("\(spec.key): parça değişti")
                // Kapak ve süre ölçümü (aynı kuyrukta, kilit dışında).
                state.resampleRequested.insert("artwork:\(spec.key)")
            }
            return
        }
        state.runs[spec.key] = run
    }
}

func measureArtwork(_ spec: PlayerSpec) {
    guard let result = runner.run(spec.artworkScript, bundleID: spec.bundleID) else { return }
    let size: Int
    if let descriptor = result.descriptor {
        size = descriptor.stringValue?.utf8.count ?? descriptor.data.count
    } else {
        size = -1
    }
    let durationResult = runner.run(spec.durationScript, bundleID: spec.bundleID)
    shared.with {
        $0.runs[spec.key]?.artworkLatencies.append(result.latency)
        $0.runs[spec.key]?.artworkSizes.append(size)
        if let value = durationResult?.descriptor?.doubleValue {
            $0.runs[spec.key]?.durationSample = value
        }
    }
}

func isPlaying(_ spec: PlayerSpec) -> Bool {
    shared.with { ($0.runs[spec.key]?.samples.last ?? $0.runs[spec.key]?.fastSamples.last)?.state == "playing" }
}

// Örnekleme döngüsü: script kuyruğunda.
runner.queue.async {
    // 1) Hızlı örnekleme (100 ms) — çözünürlük ve kısa aralık hatası.
    let fastEnd = now() + fastSeconds
    log("Hızlı örnekleme (100 ms) başladı")
    while now() < fastEnd {
        for spec in [spotify, music] { takeSnapshot(spec, fast: true) }
        Thread.sleep(forTimeInterval: 0.1)
    }
    log("Normal örnekleme (1 sn + bildirimde anında) başladı")
    for spec in [spotify, music] { measureArtwork(spec) }

    // 2) Normal örnekleme: 1 sn'de bir ve bildirim gelince hemen.
    var nextTick = now()
    var skipsDone = 0
    var nextSkip = now() + 10
    let end = startTime + duration
    while now() < end {
        let requested = shared.with { state -> Set<String> in
            let value = state.resampleRequested
            state.resampleRequested.removeAll()
            return value
        }
        let tick = now() >= nextTick
        for spec in [spotify, music] where tick || requested.contains(spec.key) {
            takeSnapshot(spec, fast: false)
        }
        for spec in [spotify, music] where requested.contains("artwork:\(spec.key)") {
            measureArtwork(spec)
        }
        if tick { nextTick += 1 }

        // 3) İsteğe bağlı atlama testi: çalan oynatıcıya "next track".
        if skipsDone < skipTests, now() >= nextSkip {
            for spec in [spotify, music] where isPlaying(spec) {
                let sent = now()
                _ = runner.run(spec.nextScript, bundleID: spec.bundleID)
                shared.with { $0.runs[spec.key]?.commandTimes.append(sent) }
                log("\(spec.key): sonraki parça komutu gönderildi")
            }
            skipsDone += 1
            nextSkip = now() + 8
        }
        Thread.sleep(forTimeInterval: 0.01)
    }
    DispatchQueue.main.async { finish() }
}

// MARK: - Analiz

struct PlayerResult: Codable {
    var installed: Bool
    var runningAtStart: Bool
    var runningAtEnd: Bool
    var launchesDuringRun: Int
    var launchesWithin2sAfterOurScript: Int
    var samples: Int
    var playingSamples: Int
    var firstCallLatency: Double?
    var snapshotLatency: Stats
    var scriptingBridgePositionLatency: Stats
    var callsOver750ms: Int
    var errorCounts: [String: Int]
    var interpolationError1s: Stats
    var interpolationError100ms: Stats
    var seeksDetected: Int
    var positionMinStep: Double?
    var trackChanges: Int
    var notifications: Int
    var notificationKeys: [String]
    var notificationInterval: Stats
    var skipCommands: Int
    var skipToNotification: Stats
    var skipToScriptDetection: Stats
    var artworkLatency: Stats
    var artworkSizes: [Int]
    var durationValue: Double?
    var durationUnit: String
}

struct SpikeResult: Codable {
    var spike = "M0-S2"
    var environment = EnvironmentInfo.current()
    var durationSeconds: Double
    var cpuPercent: Double
    var players: [String: PlayerResult]
}

func interpolationErrors(_ samples: [Sample]) -> (errors: [Double], seeks: Int) {
    var errors: [Double] = []
    var seeks = 0
    for (previous, current) in zip(samples, samples.dropFirst())
    where previous.state == "playing" && current.state == "playing" && previous.trackHash == current.trackHash {
        let predicted = previous.position + (current.mid - previous.mid)
        let error = current.position - predicted
        if abs(error) > 0.3 { seeks += 1 } else { errors.append(abs(error)) }
    }
    return (errors, seeks)
}

func analyze(_ run: PlayerRun) -> PlayerResult {
    let normal = interpolationErrors(run.samples)
    let fast = interpolationErrors(run.fastSamples)
    let allSamples = run.fastSamples + run.samples
    let steps = zip(run.fastSamples, run.fastSamples.dropFirst())
        .map { abs($1.position - $0.position) }
        .filter { $0 > 0 }
    var trackChanges = 0
    for (a, b) in zip(allSamples, allSamples.dropFirst()) where a.trackHash != b.trackHash { trackChanges += 1 }

    var toNotification: [Double] = []
    var toDetection: [Double] = []
    for command in run.commandTimes {
        if let first = run.notifications.first(where: { $0.time >= command }) {
            toNotification.append(first.time - command)
        }
        let before = run.samples.last(where: { $0.mid < command })?.trackHash
        if let detected = run.samples.first(where: { $0.mid >= command && $0.trackHash != before }) {
            toDetection.append(detected.mid - command)
        }
    }
    let intervals = zip(run.notifications, run.notifications.dropFirst()).map { $1.time - $0.time }
    let latencies = run.snapshotLatencies + run.artworkLatencies
    let launchesNearScript = run.launchesObserved.filter { launch in
        guard let last = run.lastScriptTime else { return false }
        return launch >= last && launch - last < 2
    }.count

    return PlayerResult(
        installed: run.installed,
        runningAtStart: run.runningAtStart,
        runningAtEnd: isRunning(run.spec.bundleID),
        launchesDuringRun: run.launchesObserved.count,
        launchesWithin2sAfterOurScript: launchesNearScript,
        samples: allSamples.count,
        playingSamples: allSamples.filter { $0.state == "playing" }.count,
        firstCallLatency: run.firstCallLatency,
        snapshotLatency: Stats(run.snapshotLatencies),
        scriptingBridgePositionLatency: Stats(run.bridgeLatencies),
        callsOver750ms: latencies.filter { $0 > 0.75 }.count,
        errorCounts: Dictionary(uniqueKeysWithValues: run.errorCounts.map { (String($0.key), $0.value) }),
        interpolationError1s: Stats(normal.errors),
        interpolationError100ms: Stats(fast.errors),
        seeksDetected: normal.seeks + fast.seeks,
        positionMinStep: steps.min(),
        trackChanges: trackChanges,
        notifications: run.notifications.count,
        notificationKeys: Array(Set(run.notifications.flatMap(\.keys))).sorted(),
        notificationInterval: Stats(intervals),
        skipCommands: run.commandTimes.count,
        skipToNotification: Stats(toNotification),
        skipToScriptDetection: Stats(toDetection),
        artworkLatency: Stats(run.artworkLatencies),
        artworkSizes: run.artworkSizes,
        durationValue: run.durationSample,
        durationUnit: run.spec.durationUnit
    )
}

@MainActor
func finish() {
    let runs = shared.with { $0.runs }
    var players: [String: PlayerResult] = [:]
    log("──────── Özet ────────")
    for spec in [spotify, music] {
        guard let run = runs[spec.key] else { continue }
        let result = analyze(run)
        players[spec.key] = result
        log("\(spec.key): yüklü=\(result.installed) başta çalışıyor=\(result.runningAtStart) sonda çalışıyor=\(result.runningAtEnd)")
        guard result.samples > 0 || result.errorCounts.isEmpty == false else {
            log("  örnek yok (oynatıcı kapalıydı → script gönderilmedi)")
            continue
        }
        log("  ilk çağrı: \(result.firstCallLatency.map { String(format: "%.0f ms", $0 * 1000) } ?? "-")")
        log("  snapshot gecikmesi: \(result.snapshotLatency.describeMilliseconds())")
        log("  ScriptingBridge konum: \(result.scriptingBridgePositionLatency.describeMilliseconds())")
        log("  750 ms üstü çağrı: \(result.callsOver750ms), hatalar: \(result.errorCounts)")
        log("  interpolasyon hatası (1 sn): \(result.interpolationError1s.describeMilliseconds())")
        log("  interpolasyon hatası (100 ms): \(result.interpolationError100ms.describeMilliseconds())")
        log("  seek: \(result.seeksDetected), parça değişimi: \(result.trackChanges), bildirim: \(result.notifications)")
        log("  bildirim alanları: \(result.notificationKeys.joined(separator: ", "))")
        if result.skipCommands > 0 {
            log("  atlama → bildirim: \(result.skipToNotification.describeMilliseconds())")
            log("  atlama → script ile algılama: \(result.skipToScriptDetection.describeMilliseconds())")
        }
        log("  kapak: \(result.artworkLatency.describeMilliseconds()), boyutlar: \(result.artworkSizes)")
        if result.launchesWithin2sAfterOurScript > 0 {
            log("  !! oynatıcı, spike'ın script'inden hemen sonra açıldı: \(result.launchesWithin2sAfterOurScript)")
        }
    }
    let summary = SpikeResult(durationSeconds: now() - startTime, cpuPercent: cpu.averagePercent(), players: players)
    log(String(format: "CPU ortalama: %.2f%%", summary.cpuPercent))
    Report.write(summary, to: outputPath)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.run()
