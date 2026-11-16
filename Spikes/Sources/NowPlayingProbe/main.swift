// SPDX-License-Identifier: GPL-3.0-or-later
//
// M2 elle doğrulama sondası: uygulamanın kendi NowPlaying kaynaklarını (LirevoKit) gerçek oynatıcıyla
// çalıştırır, güncellemeleri yazdırır ve parça değişim süresini ölçer (M2-T2/T3 kabul ölçütü ≤ 300 ms).
//
// Kullanım: NowPlayingProbe.app --args [--player spotify|music] [--duration 60] [--skip-test 3] [--no-network] [--out dosya.json]

import AppKit
import Core
import NowPlaying
import SpikeSupport

struct ProbeResult: Codable {
    var probe = "M2-NowPlaying"
    var environment = EnvironmentInfo.current()
    var player: String
    var updates: Int
    var snapshots: Int
    var unavailable: Int
    var trackChanges: Int
    var seeks: Int
    var corrections: Stats          // |sapma|, saniye
    var skipToNewTrack: Stats       // send(.next) → yeni parçalı ilk snapshot, saniye
    var skipToNotification: Stats   // send(.next) → oynatıcının ilk bildirimi (oynatıcının kendi geçiş süresi)
    var notificationToNewTrack: Stats   // oynatıcı bildirimi → yeni parçalı ilk snapshot (bizim algılama süremiz)
    var skipCommandErrors: [String]
    var artworkArrivals: [String]
    var finalHealth: String
    var healthChanges: [String]
}

let arguments = Arguments()
let duration = arguments.double("--duration", default: 60)
let skips = arguments.int("--skip-test", default: 0)
let playerName = arguments.string("--player") ?? "spotify"

let bus = EventBus()
let source: PolledPlayerSource
switch playerName {
case "spotify": source = .spotify(eventBus: bus)
case "music": source = .music(eventBus: bus, userAgent: arguments.flag("--no-network") ? nil : "lirevo-spikes/0.1 (+https://github.com/egebayramakgun/lirevo)")
default:
    log("!! --player spotify | music")
    exit(2)
}
let clock = PlaybackClock(eventBus: bus)

actor Recorder {
    var updates = 0, snapshots = 0, unavailable = 0, trackChanges = 0, seeks = 0
    var corrections: [Double] = []
    var skipLatencies: [Double] = []
    var skipToNotification: [Double] = []
    var notificationToTrack: [Double] = []
    var firstNotificationAfterSkip: UInt64?
    var skipErrors: [String] = []
    var artwork: [String] = []
    var lastArtworkWasNil = true
    var health: [String] = []
    var currentTrackID: String?
    var pendingSkip: (sentAt: UInt64, fromTrack: String?)?

    func record(_ update: SourceUpdate, clock: PlaybackClock) {
        updates += 1
        switch update {
        case .unavailable:
            unavailable += 1
            clock.reset()
            currentTrackID = nil
            log("kullanılamıyor (oynatıcı kapalı ya da izin yok)")
        case let .snapshot(snapshot):
            snapshots += 1
            let result = clock.ingest(snapshot)
            let id = snapshot.track?.sourceTrackID
            // Kapak: parça değişiminde ya da sonradan (arka planda çözülünce) gelebilir.
            if let art = snapshot.track?.artwork, lastArtworkWasNil || id != currentTrackID {
                let text = switch art {
                case let .data(data): "ham veri \(data.count / 1024) KB"
                case let .url(url): "URL \(url.host ?? "?")"
                }
                artwork.append(text)
                log("  kapak: \(text)")
            }
            lastArtworkWasNil = snapshot.track?.artwork == nil
            if let pending = pendingSkip, id != nil, id != pending.fromTrack {
                let latency = HostTime.seconds(from: pending.sentAt, to: HostTime.now())
                skipLatencies.append(latency)
                var detail = ""
                if let notified = firstNotificationAfterSkip {
                    let player = HostTime.seconds(from: pending.sentAt, to: notified)
                    let ours = HostTime.seconds(from: notified, to: HostTime.now())
                    skipToNotification.append(player)
                    notificationToTrack.append(ours)
                    detail = String(format: " (oynatıcı %.0f ms + algılama %.0f ms)", player * 1000, ours * 1000)
                }
                pendingSkip = nil
                log(String(format: "  atlama → yeni parça: %.0f ms%@", latency * 1000, detail))
            }
            switch result {
            case .trackChanged:
                trackChanges += 1
                currentTrackID = id
                // Parça adı yazılmaz; yalnız süre ve kapak bilgisi.
                log(String(format: "parça değişti: süre %.0f sn, kapak %@, durum %@",
                           snapshot.track?.duration ?? 0, snapshot.track?.artwork == nil ? "yok" : "var", snapshot.sample.state.rawValue))
            case let .seek(from, to):
                seeks += 1
                log(String(format: "seek: %.1f → %.1f sn", from, to))
            case .stateChanged:
                log(String(format: "durum: %@ (%.1f sn)", snapshot.sample.state.rawValue, snapshot.sample.position))
            case let .corrected(deviation):
                corrections.append(abs(deviation))
            case .ignored:
                break
            }
        }
    }

    func beginSkip() { pendingSkip = (HostTime.now(), currentTrackID); firstNotificationAfterSkip = nil }
    func playerNotified(at time: UInt64) {
        if pendingSkip != nil, firstNotificationAfterSkip == nil { firstNotificationAfterSkip = time }
    }
    func skipFailed(_ error: any Error) { skipErrors.append("\(error)"); pendingSkip = nil }
    func healthChanged(_ text: String) { health.append(text); log("sağlık: \(text)") }
}

let recorder = Recorder()

// Oynatıcının kendi bildirimi: geçiş süresini bizim algılama süremizden ayırmak için.
let notificationName = Notification.Name(playerName == "music" ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged")
let notificationToken = DistributedNotificationCenter.default().addObserver(forName: notificationName, object: nil, queue: nil) { _ in
    let time = HostTime.now()
    Task { await recorder.playerNotified(at: time) }
}

Task {
    let healthEvents = bus.subscribe(to: HealthChanged.self)
    Task { for await event in healthEvents { await recorder.healthChanged("\(event.state.label)\(event.state.reason.map { " (\($0))" } ?? "")") } }

    let stream = await source.updates()
    await source.start()
    Task { for await update in stream { await recorder.record(update, clock: clock) } }

    log("Sonda başladı: \(playerName), \(Int(duration)) sn. Çal, duraklat, seek yap, parça değiştir.")
    if skips > 0 {
        try? await Task.sleep(for: .seconds(8))
        for index in 1...skips {
            await recorder.beginSkip()
            do { try await source.send(.next) } catch { await recorder.skipFailed(error); log("!! atlama \(index) hatası: \(error)") }
            try? await Task.sleep(for: .seconds(6))
        }
    }
    let remaining = duration - (skips > 0 ? 8 + Double(skips) * 6 : 0)
    if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }

    let health = await source.health
    let result = await ProbeResult(
        player: playerName, updates: recorder.updates, snapshots: recorder.snapshots, unavailable: recorder.unavailable,
        trackChanges: recorder.trackChanges, seeks: recorder.seeks, corrections: Stats(recorder.corrections),
        skipToNewTrack: Stats(recorder.skipLatencies), skipToNotification: Stats(recorder.skipToNotification),
        notificationToNewTrack: Stats(recorder.notificationToTrack), skipCommandErrors: recorder.skipErrors, artworkArrivals: recorder.artwork,
        finalHealth: "\(health.label)\(health.reason.map { " (\($0))" } ?? "")", healthChanges: recorder.health)
    await source.stop()
    Report.write(result, to: arguments.string("--out"))
    log("düzeltmeler: \(result.corrections.describeMilliseconds())")
    log("atlama → yeni parça: \(result.skipToNewTrack.describeMilliseconds())")
    log("  oynatıcının bildirimi: \(result.skipToNotification.describeMilliseconds())")
    log("  bildirim → yeni parça (algılama): \(result.notificationToNewTrack.describeMilliseconds())")
    _ = notificationToken
    exit(0)
}

// Apple Event yanıtları ana olay döngüsünü gerektirir; App Nap zamanlayıcıları kısar (docs/spikes/S4.md).
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "NowPlaying sondası")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.run()
_ = activity
