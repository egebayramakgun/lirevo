// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Presentation
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct OverlayControllerTests {
    @Test func visibleWhilePlayingAndHiddenAfterIdleDelay() async throws {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .milliseconds(150)) { screen in NSView(frame: screen.frame) }
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        #expect(controller.rim.isVisible)
        #expect(controller.rim.panels.count == NSScreen.screens.count)

        controller.playbackChanged(.paused)
        #expect(controller.rim.isVisible)          // hemen gizlenmez
        try await Task.sleep(for: .milliseconds(400))
        #expect(!controller.rim.isVisible)
    }

    @Test func resumingCancelsPendingHide() async throws {
        let controller = OverlayController(eventBus: EventBus(), idleDelay: .milliseconds(200)) { screen in NSView(frame: screen.frame) }
        defer { controller.stop() }
        controller.playbackChanged(.playing)
        controller.playbackChanged(.paused)
        try await Task.sleep(for: .milliseconds(50))
        controller.playbackChanged(.playing)
        try await Task.sleep(for: .milliseconds(400))
        #expect(controller.rim.isVisible)
    }

    @Test func neverShownWithoutPlayback() {
        let controller = OverlayController(eventBus: EventBus()) { screen in NSView(frame: screen.frame) }
        defer { controller.stop() }
        controller.playbackChanged(.stopped)
        #expect(!controller.rim.isVisible && controller.rim.panels.isEmpty)
    }
}
