// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core

/// Ekran başına tıklanamaz, saydam katman pencereleri (docs/trd.md §4.7 `DesktopHost`, M4-T1).
///
/// - Her pencere tüm Space'lerde ve tam ekran uygulamaların yanında görünür, Mission Control'de ve ⌘` döngüsünde yer
///   almaz, fare olaylarını alttaki uygulamalara geçirir, odak almaz, ekran paylaşımından dışlanmaya çalışılır
///   (`sharingType = .none`; tüm yakalama yöntemlerinde garanti değildir).
/// - Ekran yapılandırması değişince (`didChangeScreenParametersNotification`) pencereler yeniden kurulur.
@MainActor
public final class OverlayWindowManager {
    public enum Layer: Sendable {
        /// Çerçeve ışığı: seviye `.screenSaver − 1`.
        case rim
        /// Sözler ve kart: seviye `.statusBar`.
        case content

        public var level: NSWindow.Level {
            switch self {
            case .rim: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
            case .content: .statusBar
            }
        }
    }

    public typealias ContentFactory = @MainActor (NSScreen) -> NSView

    public let layer: Layer
    public private(set) var isVisible = false
    /// Ekran kimliği (`CGDirectDisplayID`) → pencere.
    public private(set) var panels: [CGDirectDisplayID: OverlayPanel] = [:]

    private let makeContent: ContentFactory
    private var observer: (any NSObjectProtocol)?
    private let logger = Log.logger(.presentation)

    public init(layer: Layer, observeScreenChanges: Bool = true, makeContent: @escaping ContentFactory) {
        self.layer = layer
        self.makeContent = makeContent
        if observeScreenChanges {
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            }
        }
    }

    /// Ekranlara göre pencereleri kurar: yeni ekranlara pencere eklenir, kaybolanlarınki kapanır, var olanların
    /// çerçevesi güncellenir.
    public func rebuild(for screens: [NSScreen] = NSScreen.screens) {
        var seen = Set<CGDirectDisplayID>()
        for screen in screens {
            guard let id = screen.displayID else { continue }
            seen.insert(id)
            if let panel = panels[id] {
                if panel.frame != screen.frame { panel.setFrame(screen.frame, display: true) }
            } else {
                let panel = OverlayPanel(screen: screen, level: layer.level)
                panel.contentView = makeContent(screen)
                panels[id] = panel
                if isVisible { panel.orderFrontRegardless() }
            }
        }
        for (id, panel) in panels where !seen.contains(id) {
            panel.close()
            panels[id] = nil
        }
        logger.info("Katman pencereleri: \(self.panels.count, privacy: .public) ekran")
    }

    public func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible && panels.isEmpty { rebuild() }
        for panel in panels.values {
            if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        }
    }

    /// Pencereleri kapatır ve ekran değişimi gözlemini bırakır. (Yönetici bırakılmadan önce çağrılır; `isolated
    /// deinit` macOS 15.4+ çalışma zamanı ister, alt sınır 14.2.)
    public func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for panel in panels.values { panel.close() }
        panels = [:]
        isVisible = false
    }
}

/// Katman penceresi: odak almaz, tıklanamaz, saydam.
public final class OverlayPanel: NSPanel {
    public init(screen: NSScreen, level: NSWindow.Level) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        isMovable = false
        hidesOnDeactivate = false
        animationBehavior = .none
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        sharingType = .none
        setFrame(screen.frame, display: false)
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }
}

extension NSScreen {
    /// `CGDirectDisplayID` (ekranın kalıcı kimliği bu oturumda).
    public var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
