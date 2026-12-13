// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Core
import Foundation
import Testing
@testable import Platform

struct AutoHideRulesTests {
    let rules = AutoHideRules()

    /// Zoom/Keynote senaryoları ve tam ekran (M6-T6 kabul ölçütü).
    @Test func scenarios() {
        func r(_ id: String?, _ full: Bool, rules: AutoHideRules = AutoHideRules()) -> String? {
            rules.reason(bundleID: id, isFullscreen: full, ownBundleID: "app.lirevo")
        }
        #expect(r("us.zoom.xos", false) == "videoCall")                       // toplantı penceresi küçükken de
        #expect(r("com.microsoft.teams2", false) == "videoCall")
        #expect(r("com.apple.FaceTime", true) == "videoCall")
        #expect(r("com.apple.iWork.Keynote", false) == nil)                   // düzenlerken değil
        #expect(r("com.apple.iWork.Keynote", true) == "presentation")         // sunum (tam ekran)
        #expect(r("com.apple.Safari", true) == "fullscreen")                  // herhangi bir tam ekran
        #expect(r("com.apple.Safari", false) == nil)                          // tarayıcı için toplantı kuralı yok
        #expect(r("app.lirevo", true) == nil)                                 // Sahne Modu kendisi
        #expect(r(nil, true) == nil)
        #expect(r("us.zoom.xos", false, rules: AutoHideRules(videoCall: false)) == nil)
        #expect(r("com.apple.iWork.Keynote", true, rules: AutoHideRules(fullscreen: false, presentation: false)) == nil)
        #expect(r("com.apple.Safari", true, rules: AutoHideRules(fullscreen: false)) == nil)
        #expect(r("com.example.notes", false, rules: AutoHideRules(customBundleIDs: ["com.example.notes"])) == "custom")
    }

    @Test func readsDefaults() {
        let name = "AutoHideRulesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AutoHideRules(defaults: defaults) == AutoHideRules())        // varsayılanlar açık
        defaults.set(false, forKey: AutoHideRules.videoCallKey)
        defaults.set(["com.example.a"], forKey: AutoHideRules.customKey)
        let rules = AutoHideRules(defaults: defaults)
        #expect(!rules.videoCall && rules.fullscreen && rules.customBundleIDs == ["com.example.a"])
    }
}

@MainActor
@Suite(.serialized) struct ForegroundAndHotkeyTests {
    @Test func monitorPublishesChangesOnly() async {
        let bus = EventBus()
        let events = bus.subscribe(to: ForegroundAppChanged.self)
        let monitor = ForegroundAppMonitor(eventBus: bus)
        monitor.set(ForegroundAppChanged(bundleID: "us.zoom.xos", isFullscreen: false))
        monitor.set(ForegroundAppChanged(bundleID: "us.zoom.xos", isFullscreen: false))
        monitor.set(ForegroundAppChanged(bundleID: "us.zoom.xos", isFullscreen: true))
        monitor.refresh()                                                     // gerçek ön plan okunabiliyor
        bus.finishAll()
        var seen: [ForegroundAppChanged] = []
        for await e in events { seen.append(e) }
        #expect(seen.prefix(2) == [ForegroundAppChanged(bundleID: "us.zoom.xos", isFullscreen: false),
                                   ForegroundAppChanged(bundleID: "us.zoom.xos", isFullscreen: true)])
    }

    /// Çentikli ekranda ölçülen geometri (M6-T6 elle test, 2026-12-13): tam ekran Safari (0, 33, 1728, 1084) sayılır;
    /// büyütülmüş pencere (Dock görünür ya da gizli) ve normal pencere sayılmaz. Çentiksiz ekranda tam ekran 0'dan başlar.
    @Test func fullscreenGeometryOnNotchedScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let maxTop: CGFloat = 32 + ForegroundAppMonitor.topAllowance
        func covers(_ r: CGRect) -> Bool { ForegroundAppMonitor.covers(r, screen: screen, maxTop: maxTop) }
        #expect(covers(CGRect(x: 0, y: 33, width: 1728, height: 1084)))      // Safari tam ekran (ölçülen)
        #expect(covers(CGRect(x: 0, y: 0, width: 1728, height: 1117)))       // geçiş
        #expect(!covers(CGRect(x: 0, y: 33, width: 1728, height: 1010)))     // büyütülmüş, Dock görünür
        #expect(!covers(CGRect(x: 0, y: 33, width: 1728, height: 1080)))     // büyütülmüş, Dock gizli (4 pt şerit)
        #expect(!covers(CGRect(x: 0, y: 33, width: 1728, height: 75)))       // araç çubuğu penceresi
        #expect(!covers(CGRect(x: 40, y: 45, width: 1601, height: 997)))     // normal pencere (ölçülen)
        let plain = CGRect(x: 0, y: 0, width: 1920, height: 1080)            // çentiksiz: menü 25 pt
        #expect(ForegroundAppMonitor.covers(CGRect(x: 0, y: 0, width: 1920, height: 1080), screen: plain, maxTop: 8))
        #expect(!ForegroundAppMonitor.covers(CGRect(x: 0, y: 25, width: 1920, height: 1055), screen: plain, maxTop: 8))
        #expect(ForegroundAppMonitor.fullscreenAreas().count == NSScreen.screens.count)
    }

    /// Kayıt, eylem ve kaldırma. Çalışan Lirevo ⌃⌥⌘H'yi tuttuğu için testte başka bir tuş kullanılır.
    @Test func hotkeyRegistersAndFires() throws {
        let hotkeys = Hotkeys()
        var fired = 0
        let id = try hotkeys.register(Hotkeys.Shortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey))) {
            fired += 1
        }
        #expect(hotkeys.count == 1)
        hotkeys.fire(id: id)
        #expect(fired == 1)
        hotkeys.unregisterAll()
        #expect(hotkeys.count == 0)
        #expect(Hotkeys.Shortcut.panicHide.keyCode == UInt32(kVK_ANSI_H))
    }
}
