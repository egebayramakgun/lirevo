// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Palette
import Rendering
import NowPlaying
import Presentation
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct OverlayControllerTests {
    @Test func visibleWhilePlayingAndHiddenAfterIdleDelay() async throws {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .milliseconds(150))
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        #expect(controller.rim.isVisible)
        #expect(controller.rim.allPanels.count == NSScreen.screens.count * 4)
        #expect(controller.screens.count == NSScreen.screens.count)
        let allActive = controller.screens.values.allSatisfy { $0.isActive }
        #expect(allActive)

        controller.playbackChanged(.paused)
        #expect(controller.rim.isVisible)          // hemen gizlenmez
        try await Task.sleep(for: .milliseconds(400))
        #expect(!controller.rim.isVisible)
        #expect(controller.screens.values.allSatisfy { !$0.isActive })   // gizliyken çizim yok
    }

    @Test func resumingCancelsPendingHide() async throws {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .milliseconds(200))
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        controller.playbackChanged(.paused)
        try await Task.sleep(for: .milliseconds(50))
        controller.playbackChanged(.playing)
        try await Task.sleep(for: .milliseconds(400))
        #expect(controller.rim.isVisible)
    }

    @Test func neverShownWithoutPlayback() {
        let controller = OverlayController(eventBus: EventBus())
        defer { controller.stop() }
        controller.playbackChanged(.stopped)
        #expect(!controller.rim.isVisible && controller.rim.panels.isEmpty)
    }

    @Test func paletteSetsRimColors() {
        let controller = OverlayController(eventBus: EventBus())
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        let palette = ResolvedPalette(
            lyric: OKLab(hex: "#FFFFFF")!, highlight: OKLab(hex: "#FF0000")!, secondary: OKLab(hex: "#888888")!,
            rimPrimary: OKLab(hex: "#FF0000")!, rimSecondary: OKLab(hex: "#0000FF")!)
        controller.apply(palette)
        #expect(controller.params.primary.x > 0.99 && controller.params.primary.y < 0.01)
        #expect(controller.params.secondary.z > 0.99)
        #expect(controller.screens.values.allSatisfy { $0.params == controller.params })
    }

    @Test func missingMetalDegradesWithoutCrashing() async {
        let controller = OverlayController(eventBus: EventBus(), renderer: nil)
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        #expect(controller.rim.allPanels.isEmpty)
        #expect(controller.health.health == .unavailable(reason: "metal"))
    }
}
