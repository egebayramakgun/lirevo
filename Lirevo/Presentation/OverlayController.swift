// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Presentation

/// Masaüstü katmanının sahibi (M4). Şimdilik görünürlük: müzik çalarken görünür, duraklatma/durmadan
/// `idleDelay` (30 sn) sonra gizlenir (docs/app_flow.md §6 `Playing → Idle`). Tam `VisibilityPolicy` (kilit, mod,
/// gizleme kuralları) ilgili görevde gelir.
@MainActor
final class OverlayController {
    let rim: OverlayWindowManager
    private let eventBus: EventBus
    private let idleDelay: Duration
    private var task: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?

    init(eventBus: EventBus, idleDelay: Duration = .seconds(30), makeRimContent: @escaping OverlayWindowManager.ContentFactory = { screen in
        RimPlaceholderView(frame: screen.frame)
    }) {
        self.eventBus = eventBus
        self.idleDelay = idleDelay
        rim = OverlayWindowManager(layer: .rim, makeContent: makeRimContent)
    }

    func start() {
        guard task == nil else { return }
        let changes = eventBus.subscribe(to: PlaybackChanged.self)
        task = Task { [weak self] in
            for await change in changes { self?.playbackChanged(change.sample.state) }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        hideTask?.cancel()
        rim.tearDown()
    }

    func playbackChanged(_ state: PlaybackState) {
        if state == .playing {
            hideTask?.cancel()
            hideTask = nil
            rim.setVisible(true)
        } else if rim.isVisible, hideTask == nil {
            let delay = idleDelay
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.rim.setVisible(false)
                self?.hideTask = nil
            }
        }
    }
}

/// M4-T1 yer tutucu: Metal ışık (M4-T2) gelene kadar katmanın konumunu gösteren ince çerçeve.
final class RimPlaceholderView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 4
        layer?.borderColor = NSColor.systemPink.withAlphaComponent(0.8).cgColor
        layer?.cornerRadius = 10
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) kullanılmaz") }
}
