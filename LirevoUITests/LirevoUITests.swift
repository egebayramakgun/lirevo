// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest

/// M1-T2: Menü çubuğu simgesi paneli açıyor, uygulamanın normal penceresi yok.
final class LirevoUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testStatusItemOpensPanel() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()

        XCTAssertEqual(app.windows.count, 0, "Açılışta pencere olmamalı")

        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 5), "Menü çubuğu simgesi bulunamadı")
        statusItem.click()

        XCTAssertTrue(app.staticTexts["panel.emptyState"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["panel.quit"].exists)
    }

    /// M1-T5: Panelden Sistem Durumu açılıyor, satırlar listeleniyor (Debug: örnek servisler).
    @MainActor
    func testSystemStatusWindowListsSubsystems() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()

        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 5))
        statusItem.click()

        // Örnek Güncellemeler servisi `unavailable`: uyarı şeridi görünmeli.
        XCTAssertTrue(app.buttons["panel.attention"].waitForExistence(timeout: 5))

        let open = app.buttons["panel.systemStatus"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5), "Sistem Durumu penceresi açılmadı")
        for id in ["nowPlaying.spotify", "nowPlaying.music", "analysis.systemAudio", "persistence"] {
            XCTAssertTrue(
                window.descendants(matching: .any)["status.row.\(id)"].waitForExistence(timeout: 5),
                "\(id) satırı yok"
            )
        }
        XCTAssertTrue(window.descendants(matching: .any)["status.sampleNotice"].exists)
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
