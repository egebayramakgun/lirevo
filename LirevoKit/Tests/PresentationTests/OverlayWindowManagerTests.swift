// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Testing
@testable import Presentation

@MainActor
@Suite(.serialized) struct OverlayWindowManagerTests {
    private func manager(_ layer: OverlayWindowManager.Layer = .rim) -> OverlayWindowManager {
        OverlayWindowManager(layer: layer, observeScreenChanges: false) { _ in NSView() }
    }

    @Test func createsOnePanelPerScreenWithOverlayProperties() throws {
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: screens)
        #expect(m.panels.count == screens.count)
        for screen in screens {
            let id = try #require(screen.displayID)
            let panel = try #require(m.panels[id])
            #expect(panel.frame == screen.frame)
            #expect(panel.ignoresMouseEvents)
            #expect(!panel.isOpaque && panel.backgroundColor == .clear && !panel.hasShadow)
            #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
            #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
            #expect(panel.collectionBehavior.contains(.stationary))
            #expect(panel.collectionBehavior.contains(.ignoresCycle))
            #expect(panel.sharingType == .none)
            #expect(!panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.styleMask.contains(.borderless))
            #expect(panel.level.rawValue == NSWindow.Level.screenSaver.rawValue - 1)
        }
    }

    @Test func contentLayerUsesStatusBarLevel() throws {
        let m = manager(.content)
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        #expect(m.panels.values.allSatisfy { $0.level == .statusBar })
    }

    @Test func visibilityOrdersPanelsInAndOut() throws {
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        #expect(m.panels.values.allSatisfy { !$0.isVisible })
        m.setVisible(true)
        #expect(m.panels.values.allSatisfy { $0.isVisible })
        m.setVisible(false)
        #expect(m.panels.values.allSatisfy { !$0.isVisible })
    }

    @Test func rebuildClosesPanelsForRemovedScreens() throws {
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        let before = m.panels.values.map { $0 }
        m.rebuild(for: [])
        #expect(m.panels.isEmpty)
        #expect(before.allSatisfy { !$0.isVisible })
        // Ekranlar geri gelince yeni pencereler kurulur; görünürlük korunur.
        m.setVisible(true)
        #expect(m.panels.count == NSScreen.screens.count)
        #expect(m.panels.values.allSatisfy { $0.isVisible })
    }

    @Test func visiblePanelIsListedByWindowServerAboveNormalWindows() throws {
        // Test sürecinde pencere sunucusu bağlantısı için uygulama nesnesi ve kısa bir olay döngüsü gerekir.
        _ = NSApplication.shared
        let m = manager()
        defer { m.tearDown() }
        m.setVisible(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let numbers = Set(m.panels.values.map { CGWindowID($0.windowNumber) })
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let ours = list.filter { numbers.contains(($0[kCGWindowNumber as String] as? CGWindowID) ?? 0) }
        #expect(ours.count == numbers.count, "pencere sunucusunda görünür değil")
        for info in ours {
            #expect((info[kCGWindowLayer as String] as? Int ?? 0) > Int(CGWindowLevelForKey(.normalWindow)))
            // Paylaşım dışı: pencere sunucusu paylaşım durumunu "yok" (0) bildirir.
            #expect((info[kCGWindowSharingState as String] as? Int) == 0)
        }
    }
}
