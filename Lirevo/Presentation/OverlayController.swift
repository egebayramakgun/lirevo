// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import os
import Palette
import Presentation
import Rendering

/// Masaüstü katmanının sahibi (M4). Şimdilik görünürlük: müzik çalarken görünür, duraklatma/durmadan
/// `idleDelay` (30 sn) sonra gizlenir (docs/app_flow.md §6 `Playing → Idle`). Tam `VisibilityPolicy` (kilit, mod,
/// gizleme kuralları) ilgili görevde gelir.
///
/// Işık: ekran başına `RimLightScreen` (dört şerit pencere, Metal). Renk paletten (`rimPrimary`, `rimSecondary`).
/// Metal kullanılamazsa ışık çizilmez, `rimLight` sağlığı `unavailable(metal)` olur; uygulama çalışmayı sürdürür.
@MainActor
final class OverlayController {
    let rim: OverlayWindowManager
    let health: RimLightHealth
    private(set) var screens: [CGDirectDisplayID: RimLightScreen] = [:]
    private(set) var params = RimParams()
    private let renderer: RimLightRenderer?
    private let eventBus: EventBus
    private let idleDelay: Duration
    private var tasks: [Task<Void, Never>] = []
    private var hideTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private let logger = Log.logger(.rendering)

    /// Ayarlar penceresi (M7) gelene kadar notch modu bu tercihten okunur: `wrap` (varsayılan) ya da `skip`.
    static let notchModeKey = "rim.notch"

    init(eventBus: EventBus, idleDelay: Duration = .seconds(30), renderer: RimLightRenderer? = try? RimLightRenderer(),
         defaults: UserDefaults = .standard) {
        params.notch = defaults.string(forKey: Self.notchModeKey).flatMap(NotchMode.init(rawValue:)) ?? .wrap
        self.eventBus = eventBus
        self.idleDelay = idleDelay
        self.renderer = renderer
        health = RimLightHealth(state: renderer == nil ? .unavailable(reason: "metal") : .ok)
        var makeScreen: (@MainActor (NSScreen) -> [OverlayWindowManager.Piece])?
        rim = OverlayWindowManager(layer: .rim) { screen in makeScreen?(screen) ?? [] }
        makeScreen = { [weak self] screen in self?.makePieces(for: screen) ?? [] }
        rim.onScreenRemoved = { [weak self] id in
            self?.screens.removeValue(forKey: id)?.invalidate()
        }
    }

    private func makePieces(for screen: NSScreen) -> [OverlayWindowManager.Piece] {
        guard let renderer, let id = screen.displayID else { return [] }
        let light = RimLightScreen(screen: screen, renderer: renderer, params: params)
        screens[id] = light
        light.setActive(rim.isVisible)
        return light.pieces.map { OverlayWindowManager.Piece(frame: $0.frame, view: $0.view) }
    }

    func start() {
        guard tasks.isEmpty else { return }
        let playback = eventBus.subscribe(to: PlaybackChanged.self)
        let palettes = eventBus.subscribe(to: PaletteReady.self)
        tasks = [
            Task { [weak self] in for await change in playback { self?.playbackChanged(change.sample.state) } },
            Task { [weak self] in for await event in palettes { self?.apply(event.palette) } },
        ]
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        hideTask?.cancel()
        statsTask?.cancel()
        rim.tearDown()
    }

    func apply(_ palette: ResolvedPalette) {
        params.primary = Self.linear(palette.rimPrimary)
        params.secondary = Self.linear(palette.rimSecondary)
        for light in screens.values { light.params = params }
    }

    static func linear(_ color: OKLab) -> SIMD3<Float> {
        let c = color.clampedToSRGB().linearSRGB
        return SIMD3(Float(min(max(c.x, 0), 1)), Float(min(max(c.y, 0), 1)), Float(min(max(c.z, 0), 1)))
    }

    func playbackChanged(_ state: PlaybackState) {
        if state == .playing {
            hideTask?.cancel()
            hideTask = nil
            setVisible(true)
        } else if rim.isVisible, hideTask == nil {
            let delay = idleDelay
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.setVisible(false)
                self?.hideTask = nil
            }
        }
    }

    private func setVisible(_ visible: Bool) {
        rim.setVisible(visible)
        for light in screens.values { light.setActive(visible) }
        statsTask?.cancel()
        statsTask = nil
        guard visible, let renderer else { return }
        // Görünürken 10 sn'de bir GPU süresi (teşhis; docs/manual_tests/M4.md).
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                let times = renderer.recentGPUTimes.sorted()
                guard !times.isEmpty, let self else { continue }
                let median = times[times.count / 2] * 1000, p95 = times[Int(Double(times.count - 1) * 0.95)] * 1000
                self.logger.info("Işık GPU: medyan \(median, format: .fixed(precision: 3), privacy: .public) ms, p95 \(p95, format: .fixed(precision: 3), privacy: .public) ms, \(times.count, privacy: .public) kare")
            }
        }
    }
}

/// `rimLight` alt sisteminin sağlığı (Sistem Durumu).
final class RimLightHealth: HealthReporting, @unchecked Sendable {
    let id = SubsystemID.rimLight
    private let state: OSAllocatedUnfairLock<HealthState>
    init(state: HealthState) { self.state = OSAllocatedUnfairLock(initialState: state) }
    var health: HealthState { state.withLock { $0 } }
}
