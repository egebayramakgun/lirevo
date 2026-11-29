// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest

/// M2-T6 elle test adımlarının otomatik kısmı (docs/manual_tests/M2.md). Sistem izin istemine yanıt
/// kullanıcıya aittir; bu testler istem çıkınca uzun süre bekler.
///
/// Normal test koşularında atlanır. Çalıştırma:
/// `TEST_RUNNER_LIREVO_PERMISSION_TESTS=1 TEST_RUNNER_LIREVO_PLAYER=spotify xcodebuild … -only-testing:LirevoUITests/PermissionUITests/<test>`
final class PermissionUITests: XCTestCase {
    private var player = "spotify"
    private var rowID: String { "status.row.nowPlaying.\(player)" }
    private func actionID(_ kind: String) -> String { "status.action.nowPlaying.\(player).\(kind)" }

    override func setUpWithError() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["LIREVO_PERMISSION_TESTS"] == "1", "Elle başlatılan izin testi")
        player = environment["LIREVO_PLAYER"] ?? "spotify"
    }

    @MainActor
    private func openSystemStatus() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)"]
        app.launch()
        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 10))
        statusItem.click()
        let open = app.buttons["panel.systemStatus"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5), "Sistem Durumu penceresi açılmadı")
        return (app, window)
    }

    @MainActor
    private func element(_ window: XCUIElement, _ id: String) -> XCUIElement {
        window.descendants(matching: .any)[id]
    }

    @MainActor
    private func rowState(_ window: XCUIElement, _ state: String) -> XCUIElement {
        element(window, rowID).staticTexts[state]
    }

    /// A: açılışta istem yok; satır "Unavailable" ve "Allow…" düğmesi.
    @MainActor
    func testA_noPromptAtLaunchAndAllowButton() throws {
        let (_, window) = openSystemStatus()
        XCTAssertTrue(element(window, rowID).waitForExistence(timeout: 10), "\(player) satırı yok")
        XCTAssertTrue(element(window, actionID("allow")).waitForExistence(timeout: 15), "Allow… düğmesi yok")
        XCTAssertTrue(rowState(window, "Unavailable").exists)
        // Birkaç yoklama turu boyunca kendiliğinden değişmemeli (script gönderilmiyor, istem açılmıyor).
        Thread.sleep(forTimeInterval: 12)
        XCTAssertTrue(element(window, actionID("allow")).exists)
        XCTAssertTrue(rowState(window, "Unavailable").exists)
    }

    /// B: "Allow…" → sistem istemi (kullanıcı İzin Ver'e basar) → satır "Working", düğme yok.
    @MainActor
    func testB_allowGrantsAccess() throws {
        let (_, window) = openSystemStatus()
        let allow = element(window, actionID("allow"))
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "Allow… düğmesi yok")
        allow.click()
        XCTAssertTrue(rowState(window, "Working").waitForExistence(timeout: 180), "İzin verildikten sonra satır Working olmadı")
        XCTAssertFalse(element(window, actionID("allow")).exists)
        XCTAssertFalse(element(window, actionID("openSettings")).exists)
    }

    /// C: "Allow…" → kullanıcı İzin Verme der → "Open Settings" → Sistem Ayarları; kullanıcı orada açar → "Working".
    @MainActor
    func testC_denyThenEnableInSettings() throws {
        let (_, window) = openSystemStatus()
        let allow = element(window, actionID("allow"))
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "Allow… düğmesi yok")
        allow.click()
        let openSettings = element(window, actionID("openSettings"))
        XCTAssertTrue(openSettings.waitForExistence(timeout: 180), "Reddedince Open Settings düğmesi çıkmadı")
        XCTAssertTrue(rowState(window, "Unavailable").exists)
        openSettings.click()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.systempreferences")
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 15), "Sistem Ayarları açılmadı")
        XCTAssertTrue(rowState(window, "Working").waitForExistence(timeout: 300), "Ayarlardan izin açılınca satır toparlanmadı")
    }

    /// F (M3-T1): sistem sesi. "Allow…" → sistem istemi (kullanıcı İzin Ver'e basar) → müzik çalarken satır
    /// 20 sn boyunca "Working" kalır (izin yoksa 3 sn sessizlikten sonra "Limited" olurdu).
    @MainActor
    func testF_systemAudioAllowAndReceive() throws {
        let (_, window) = openSystemStatus()
        let row = "status.row.analysis.systemAudio"
        XCTAssertTrue(element(window, row).waitForExistence(timeout: 10), "Sistem sesi satırı yok")
        let allow = element(window, "status.action.analysis.systemAudio.allow")
        XCTAssertTrue(allow.waitForExistence(timeout: 10), "Allow… düğmesi yok")
        allow.click()
        // Kullanıcının istemi yanıtlaması için süre; ardından müzik çalarken satır Working kalmalı.
        Thread.sleep(forTimeInterval: TimeInterval(ProcessInfo.processInfo.environment["LIREVO_PROMPT_WAIT"] ?? "45") ?? 45)
        for _ in 0..<20 {
            XCTAssertTrue(element(window, row).staticTexts["Working"].exists, "Sistem sesi satırı Working değil")
            XCTAssertFalse(element(window, "status.action.analysis.systemAudio.openSettings").exists)
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// D: oynatıcılar kapalı → iki satır da "Working", düğme yok.
    @MainActor
    func testD_playersClosed() throws {
        let (_, window) = openSystemStatus()
        for id in ["spotify", "music"] {
            let row = element(window, "status.row.nowPlaying.\(id)")
            XCTAssertTrue(row.waitForExistence(timeout: 10), "\(id) satırı yok")
            XCTAssertTrue(row.staticTexts["Working"].waitForExistence(timeout: 10), "\(id) Working değil")
            XCTAssertFalse(element(window, "status.action.nowPlaying.\(id).allow").exists)
            XCTAssertFalse(element(window, "status.action.nowPlaying.\(id).openSettings").exists)
        }
        Thread.sleep(forTimeInterval: 10)
    }
}
