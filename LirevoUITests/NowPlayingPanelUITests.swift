// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest

/// M2-T8: menü panelinde "Şimdi çalıyor" gerçek oynatıcıyla. Oynatıcıda bir parça açık ve Lirevo'nun
/// Otomasyon izni verilmiş olmalı; normal koşularda atlanır (`TEST_RUNNER_LIREVO_LIVE_TESTS=1`).
final class NowPlayingPanelUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIREVO_LIVE_TESTS"] == "1", "Canlı oynatıcı testi")
    }

    @MainActor
    private func openPanel() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10))
        statusItem.click()
        return app
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        // Yalnız panel bölümü (tüm ekran değil).
        let attachment = XCTAttachment(screenshot: app.descendants(matching: .any)["panel.nowPlaying"].firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Yalnız okur: başlık, sanatçı, kaynak, kapak alanı, palet ve senkron kaydırıcısı görünür.
    @MainActor
    func testPanelShowsNowPlaying() throws {
        let app = openPanel()
        let title = app.staticTexts["panel.nowPlaying.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Başlık görünmedi")
        XCTAssertFalse(text(title).isEmpty)
        XCTAssertTrue(app.staticTexts["panel.nowPlaying.artist"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["panel.nowPlaying.source"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["panel.palette"].waitForExistence(timeout: 15), "Palet görünmedi")
        XCTAssertTrue(app.descendants(matching: .any)["panel.sync.slider"].exists)
        XCTAssertTrue(app.buttons["panel.control.playPause"].exists)
        XCTAssertFalse(app.staticTexts["panel.emptyState"].exists)
        Thread.sleep(forTimeInterval: 2)   // kapak indirmesi
        attachScreenshot(app, name: "panel")
    }

    /// Kontroller: çal/duraklat iki kez (durum geri döner), sonraki parça → başlık değişir, önceki parça.
    @MainActor
    func testPanelControlsDriveThePlayer() throws {
        let app = openPanel()
        let title = app.staticTexts["panel.nowPlaying.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        let playPause = app.buttons["panel.control.playPause"]
        let before = playPause.label
        playPause.click()
        XCTAssertTrue(waitUntil(timeout: 5) { playPause.label != before }, "Çal/duraklat etiketi değişmedi")
        playPause.click()
        XCTAssertTrue(waitUntil(timeout: 5) { playPause.label == before }, "Durum geri dönmedi")

        let firstTitle = text(title)
        app.buttons["panel.control.next"].click()
        XCTAssertTrue(waitUntil(timeout: 5) { self.text(title) != firstTitle }, "Sonraki parça başlığı değiştirmedi")
        attachScreenshot(app, name: "after-next")
        app.buttons["panel.control.previous"].click()
    }

    /// macOS'ta `Text` içeriği `value`'da, düğmelerde `label`'da.
    @MainActor
    private func text(_ element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }
}
