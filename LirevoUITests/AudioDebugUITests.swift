// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest

/// M3-T6: ses analizi debug penceresi ve Sistem Durumu açıklaması, gerçek müzikle (müzik çalıyor ve sistem sesi
/// izni verilmiş olmalı). Normal koşularda atlanır (`TEST_RUNNER_LIREVO_LIVE_TESTS=1`).
final class AudioDebugUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIREVO_LIVE_TESTS"] == "1", "Canlı ses testi")
    }

    @MainActor
    func testDebugWindowAndStatusDetailShowLiveAnalysis() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10))
        statusItem.click()
        let debug = app.buttons["panel.audioDebug"]
        XCTAssertTrue(debug.waitForExistence(timeout: 5))
        debug.click()

        let window = app.windows["Audio Analysis"]
        XCTAssertTrue(window.waitForExistence(timeout: 5), "Debug penceresi açılmadı")
        let mode = window.staticTexts["audioDebug.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, (mode.value as? String) != "Analyzing" { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(mode.value as? String, "Analyzing")
        // Tempo oturması için bekle; ardından 4 sn arayla üç görüntü (tek an yanıltıcı olabilir).
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        for i in 1...3 {
            let shot = XCTAttachment(screenshot: window.screenshot())
            shot.name = "audio-debug-\(i)"
            shot.lifetime = .keepAlways
            add(shot)
            RunLoop.current.run(until: Date().addingTimeInterval(4))
        }

        // Panel açıksa simgeye tıklamak onu kapatır: yalnız kapalıysa aç.
        let status = app.buttons["panel.systemStatus"]
        if !status.exists { statusItem.click() }
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.click()
        let statusWindow = app.windows["System Status"]
        XCTAssertTrue(statusWindow.waitForExistence(timeout: 5))
        let detail = statusWindow.descendants(matching: .any)["status.detail.analysis.systemAudio"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "Sistem sesi açıklaması yok")
        let rowShot = XCTAttachment(screenshot: statusWindow.screenshot())
        rowShot.name = "system-status"
        rowShot.lifetime = .keepAlways
        add(rowShot)
    }
}
