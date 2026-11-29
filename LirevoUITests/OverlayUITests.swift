// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import XCTest

/// M4-T1: katman penceresi gerçek oynatıcıyla. Müzik çalıyor olmalı; test panelden duraklatıp ~35 sn sonra yeniden
/// başlatır. Normal koşularda atlanır (`TEST_RUNNER_LIREVO_LIVE_TESTS=1`).
final class OverlayUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIREVO_LIVE_TESTS"] == "1", "Canlı katman testi")
    }

    /// Pencere sunucusundaki Lirevo katman pencereleri (seviye 999 = screenSaver − 1).
    private func overlayWindows() -> [[String: Any]] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter {
            ($0[kCGWindowOwnerName as String] as? String) == "Lirevo"
                && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.screenSaverWindow)) - 1
        }
    }

    private func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    @MainActor
    func testOverlayFollowsPlaybackWithIdleDelay() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(wait(10) { !overlayWindows().isEmpty }, "Müzik çalarken katman penceresi yok")
        let screens = NSScreen.screens.count
        XCTAssertEqual(overlayWindows().count, screens, "Ekran başına bir pencere olmalı")
        XCTAssertTrue(overlayWindows().allSatisfy { ($0[kCGWindowSharingState as String] as? Int) == 0 })

        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10))
        statusItem.click()
        let playPause = app.buttons["panel.control.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 10))
        playPause.click()   // duraklat

        // 30 sn dolmadan kaybolmamalı, ~30 sn sonra kaybolmalı.
        XCTAssertFalse(wait(25) { overlayWindows().isEmpty }, "Duraklatınca 30 sn dolmadan kayboldu")
        XCTAssertTrue(wait(12) { overlayWindows().isEmpty }, "Duraklatmadan 30 sn sonra kaybolmadı")

        if !playPause.exists { statusItem.click() }
        XCTAssertTrue(playPause.waitForExistence(timeout: 10))
        playPause.click()   // devam
        XCTAssertTrue(wait(5) { !overlayWindows().isEmpty }, "Çalma sürünce katman geri gelmedi")
    }
}
