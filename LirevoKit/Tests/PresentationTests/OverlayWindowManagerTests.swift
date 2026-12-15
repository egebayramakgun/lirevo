// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import CoreGraphics
import Testing
@testable import Presentation

@MainActor
@Suite(.serialized) struct OverlayWindowManagerTests {
    /// Test parçaları: üst ve sol kenarda iki şerit (ekrana göre, AppKit koordinatları).
    private func pieces(_ screen: ScreenDescriptor) -> [OverlayWindowManager.Piece] {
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
        let screens = ScreenDescriptor.current
        try #require(!screens.isEmpty)
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: screens)
        #expect(m.allPanels.count == screens.count * 2)
        for screen in screens {
            let id = screen.id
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
        m.rebuild(for: ScreenDescriptor.current)
        #expect(m.allPanels.allSatisfy { $0.level == .statusBar })
    }

    @Test func visibilityOrdersPanelsInAndOut() {
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: ScreenDescriptor.current)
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
        m.rebuild(for: ScreenDescriptor.current)
        let before = m.allPanels
        m.rebuild(for: [])
        #expect(m.panels.isEmpty)
        #expect(before.allSatisfy { !$0.isVisible })
        #expect(Set(removed) == Set(ScreenDescriptor.current.map(\.id)))
        m.setVisible(true)
        #expect(m.allPanels.count == ScreenDescriptor.current.count * 2)
        #expect(m.allPanels.allSatisfy { $0.isVisible })
    }

    @Test func unchangedScreensAreNotRebuilt() {
        var calls = 0
        let m = OverlayWindowManager(layer: .rim, observeScreenChanges: false) { screen in
            calls += 1
            return pieces(screen)
        }
        defer { m.tearDown() }
        m.rebuild(for: ScreenDescriptor.current)
        m.rebuild(for: ScreenDescriptor.current)
        #expect(calls == ScreenDescriptor.current.count)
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

    // MARK: M4-T6 — ekran tak/çıkar, çözünürlük ve ölçek değişimi (sahte ekranlarla)

    private let a = ScreenDescriptor(id: 9101, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), backingScale: 2, isBuiltin: true)
    private let b = ScreenDescriptor(id: 9102, frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440), backingScale: 1, isBuiltin: false)

    @Test func pluggingAndUnpluggingScreensAddsAndRemovesOnlyThatScreen() {
        let m = manager()
        var removed: [CGDirectDisplayID] = []
        m.onScreenRemoved = { removed.append($0) }
        defer { m.tearDown() }
        m.rebuild(for: [a])                                        // gerçek ekranlar karışmasın: önce kur, sonra göster
        m.setVisible(true)
        let aPanels = m.panels[a.id]!
        m.rebuild(for: [a, b])                                     // tak
        #expect(m.panels[a.id]!.map(ObjectIdentifier.init) == aPanels.map(ObjectIdentifier.init))
        #expect(m.panels[b.id]?.count == 2 && m.panels[b.id]!.allSatisfy { $0.isVisible })
        #expect(m.panels[b.id]![0].frame.minX == b.frame.minX)
        m.rebuild(for: [a])                                        // çıkar
        #expect(m.panels[b.id] == nil && m.screens[b.id] == nil)
        #expect(removed == [b.id])
        #expect(m.panels[a.id]!.map(ObjectIdentifier.init) == aPanels.map(ObjectIdentifier.init))
        #expect(aPanels.allSatisfy { $0.isVisible })
    }

    @Test func resolutionChangeReplacesPanelsWithoutGap() throws {
        var during: [Bool] = []
        var manager: OverlayWindowManager?
        let m = OverlayWindowManager(layer: .rim, observeScreenChanges: false) { screen in
            // İçerik üretilirken eski pencereler hâlâ görünür olmalı (yeni önce açılır, eski sonra kapanır).
            if let old = manager?.panels[screen.id] { during.append(old.allSatisfy(\.isVisible)) }
            return self.pieces(screen)
        }
        manager = m
        var removed: [CGDirectDisplayID] = []
        m.onScreenRemoved = { removed.append($0) }
        defer { m.tearDown() }
        m.rebuild(for: [a])                                        // gerçek ekranlar karışmasın: önce kur, sonra göster
        m.setVisible(true)
        let old = m.panels[a.id]!
        let scaled = ScreenDescriptor(id: a.id, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), backingScale: 2, isBuiltin: true)
        m.rebuild(for: [scaled])
        #expect(during == [true])
        #expect(removed.isEmpty)                                   // değişim kaldırma sayılmaz
        let new = try #require(m.panels[a.id])
        #expect(Set(new.map(ObjectIdentifier.init)).isDisjoint(with: old.map(ObjectIdentifier.init)))
        #expect(new.allSatisfy(\.isVisible) && old.allSatisfy { !$0.isVisible })
        #expect(new[0].frame.width == 1512 && m.screens[a.id] == scaled)
    }

    @Test func scaleOrArrangementChangeAlsoRebuilds() {
        var calls = 0
        let m = OverlayWindowManager(layer: .rim, observeScreenChanges: false) { screen in
            calls += 1
            return self.pieces(screen)
        }
        defer { m.tearDown() }
        m.rebuild(for: [b])
        m.rebuild(for: [ScreenDescriptor(id: b.id, frame: b.frame, backingScale: 2, isBuiltin: false)])     // ölçek
        let moved = ScreenDescriptor(id: b.id, frame: b.frame.offsetBy(dx: -4288, dy: 0), backingScale: 2, isBuiltin: false)
        m.rebuild(for: [moved])                                                                             // yerleşim
        m.rebuild(for: [moved])                                                                             // aynı
        #expect(calls == 3)
        #expect(m.panels[b.id]![0].frame.minX == moved.frame.minX)
    }

    @Test func duplicateScreenEntriesAreIgnored() {
        let m = manager()
        defer { m.tearDown() }
        m.rebuild(for: [a, a])
        #expect(m.allPanels.count == 2)
    }
}

/// M7-T7: katman pencereleri VoiceOver'da görünmez (önceden içeriği boş "sistem iletişim kutusu" okunuyordu).
@MainActor
@Test func overlayPanelsAreHiddenFromAccessibility() {
    let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 10, height: 10), screenFrame: .zero, level: .statusBar)
    #expect(!panel.isAccessibilityElement() && panel.accessibilityChildren()?.isEmpty == true)
    panel.close()
}
