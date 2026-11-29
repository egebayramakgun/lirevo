// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Testing
@testable import Presentation

@MainActor
@Suite(.serialized) struct OverlayWindowManagerTests {
    /// Test parçaları: üst ve sol kenarda iki şerit (ekrana göre, AppKit koordinatları).
    private func pieces(_ screen: NSScreen) -> [OverlayWindowManager.Piece] {
        let size = screen.frame.size
        return [
            .init(frame: CGRect(x: 0, y: size.height - 50, width: size.width, height: 50), view: NSView()),
            .init(frame: CGRect(x: 0, y: 0, width: 50, height: size.height - 50), view: NSView()),
        ]
    }

    private func manager(_ layer: OverlayWindowManager.Layer = .rim) -> OverlayWindowManager {
        OverlayWindowManager(layer: layer, observeScreenChanges: false) { pieces($0) }
    }

    @Test func createsPanelsPerPieceWithOverlayProperties() throws {
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: screens)
        #expect(m.allPanels.count == screens.count * 2)
        for screen in screens {
            let id = try #require(screen.displayID)
            let panels = try #require(m.panels[id])
            #expect(panels.count == 2)
            // Parça çerçeveleri ekranın konumuna göre kaydırılır; tam ekran pencere yok.
            #expect(panels[0].frame == CGRect(x: screen.frame.minX, y: screen.frame.maxY - 50, width: screen.frame.width, height: 50))
            #expect(panels.allSatisfy { $0.frame != screen.frame })
            for panel in panels {
                #expect(panel.ignoresMouseEvents)
                #expect(!panel.isOpaque && panel.backgroundColor == .clear && !panel.hasShadow)
                #expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]))
                #expect(panel.sharingType == .none)
                #expect(!panel.canBecomeKey && !panel.canBecomeMain)
                #expect(panel.styleMask.contains(.nonactivatingPanel) && panel.styleMask.contains(.borderless))
                #expect(panel.level.rawValue == NSWindow.Level.screenSaver.rawValue - 1)
                #expect(panel.contentView?.frame.size == panel.frame.size)
            }
        }
    }

    @Test func contentLayerUsesStatusBarLevel() {
        let m = manager(.content)
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        #expect(m.allPanels.allSatisfy { $0.level == .statusBar })
    }

    @Test func visibilityOrdersPanelsInAndOut() {
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        #expect(m.allPanels.allSatisfy { !$0.isVisible })
        m.setVisible(true)
        #expect(m.allPanels.allSatisfy { $0.isVisible })
        m.setVisible(false)
        #expect(m.allPanels.allSatisfy { !$0.isVisible })
    }

    @Test func rebuildClosesPanelsForRemovedScreensAndReports() {
        let m = manager()
        var removed: [CGDirectDisplayID] = []
        m.onScreenRemoved = { removed.append($0) }
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        let before = m.allPanels
        m.rebuild(for: [])
        #expect(m.panels.isEmpty)
        #expect(before.allSatisfy { !$0.isVisible })
        #expect(Set(removed) == Set(NSScreen.screens.compactMap(\.displayID)))
        m.setVisible(true)
        #expect(m.allPanels.count == NSScreen.screens.count * 2)
        #expect(m.allPanels.allSatisfy { $0.isVisible })
    }

    @Test func unchangedScreensAreNotRebuilt() {
        var calls = 0
        let m = OverlayWindowManager(layer: .rim, observeScreenChanges: false) { screen in
            calls += 1
            return pieces(screen)
        }
        defer { m.tearDown() }
        m.rebuild(for: NSScreen.screens)
        m.rebuild(for: NSScreen.screens)
        #expect(calls == NSScreen.screens.count)
    }

    @Test func visiblePanelsAreListedByWindowServerAboveNormalWindows() {
        _ = NSApplication.shared
        let m = manager()
        defer { m.tearDown() }
        m.setVisible(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let numbers = Set(m.allPanels.map { CGWindowID($0.windowNumber) })
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let ours = list.filter { numbers.contains(($0[kCGWindowNumber as String] as? CGWindowID) ?? 0) }
        #expect(ours.count == numbers.count, "pencere sunucusunda görünür değil")
        for info in ours {
            #expect((info[kCGWindowLayer as String] as? Int ?? 0) > Int(CGWindowLevelForKey(.normalWindow)))
            #expect((info[kCGWindowSharingState as String] as? Int) == 0)
        }
    }
}
