// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core

/// Ekran başına tıklanamaz, saydam katman pencereleri (docs/trd.md §4.7 `DesktopHost`, M4-T1).
///
/// - Her pencere tüm Space'lerde ve tam ekran uygulamaların yanında görünür, Mission Control'de ve ⌘` döngüsünde yer
///   almaz, fare olaylarını alttaki uygulamalara geçirir, odak almaz, ekran paylaşımından dışlanmaya çalışılır
///   (`sharingType = .none`; tüm yakalama yöntemlerinde garanti değildir).
/// - Ekran yapılandırması değişince (`didChangeScreenParametersNotification`) pencereler yeniden kurulur (M4-T6):
///   yeni ekrana pencere eklenir, çıkarılan ekranınkiler kapanır, çerçevesi veya ölçeği değişen ekranın pencereleri
///   **önce yenisi açılıp sonra eskisi kapatılarak** değiştirilir (arada boş kare yok). Değişmeyen ekrana dokunulmaz.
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

    /// Bir ekrandaki pencere parçası: ekrana göre çerçeve (AppKit, y yukarı) ve içerik.
    public struct Piece {
        public let frame: CGRect
        public let view: NSView
        public init(frame: CGRect, view: NSView) {
            self.frame = frame
            self.view = view
        }
    }

    /// Ekran için parçalar. Tam ekran tek parça yerine yalnız gereken alanlar (ör. ışık şeritleri) önerilir:
    /// tam ekran pencere üçüncü taraf ekran görüntüsü araçlarında sorun çıkarıyor (docs/manual_tests/M4.md).
    public typealias ContentFactory = @MainActor (ScreenDescriptor) -> [Piece]

    public let layer: Layer
    public private(set) var isVisible = false
    /// Ekran kimliği (`CGDirectDisplayID`) → pencereler.
    public private(set) var panels: [CGDirectDisplayID: [OverlayPanel]] = [:]
    /// Kurulu ekranlar (son yeniden kurulumdaki tanımlar).
    public private(set) var screens: [CGDirectDisplayID: ScreenDescriptor] = [:]
    /// Bir ekranın pencereleri kalıcı olarak kapandığında (ekran çıkarıldı, `tearDown`). Ekran değiştirilirken
    /// çağrılmaz; içerik üretici aynı kimlik için yeniden çağrılır.
    public var onScreenRemoved: (@MainActor (CGDirectDisplayID) -> Void)?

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
                MainActor.assumeIsolated {
                    // Hiç gösterilmemişse kurulacak bir şey yok; ilk gösterimde güncel ekranlarla kurulur.
                    guard let self, self.isVisible || !self.panels.isEmpty else { return }
                    self.rebuild()
                }
            }
        }
    }

    /// Ekranlara göre pencereleri kurar (bkz. tür açıklaması).
    public func rebuild(for descriptors: [ScreenDescriptor] = ScreenDescriptor.current) {
        var seen = Set<CGDirectDisplayID>()
        var added = 0, replaced = 0, removed = 0
        for screen in descriptors {
            let id = screen.id
            guard seen.insert(id).inserted else { continue }
            let old = panels[id]
            if old != nil, screens[id] == screen { continue }
            // Yeni ekran ya da çerçevesi/ölçeği değişmiş ekran: parçalar yeniden üretilir (şerit boyutları ekrana
            // bağlı). Yeni pencereler önce öne alınır, eskiler sonra kapanır.
            let created = makeContent(screen).map { piece -> OverlayPanel in
                let frame = piece.frame.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
                let panel = OverlayPanel(frame: frame, screenFrame: screen.frame, level: layer.level)
                piece.view.frame = CGRect(origin: .zero, size: frame.size)
                panel.contentView = piece.view
                if isVisible { panel.orderFrontRegardless() }
                return panel
            }
            panels[id] = created
            screens[id] = screen
            old?.forEach { $0.close() }
            if old == nil { added += 1 } else { replaced += 1 }
        }
        for id in panels.keys where !seen.contains(id) {
            removePanels(for: id)
            removed += 1
        }
        guard added + replaced + removed > 0 else { return }
        logger.info("Katman pencereleri (\(String(describing: self.layer), privacy: .public)): \(self.panels.count, privacy: .public) ekran; +\(added, privacy: .public) ~\(replaced, privacy: .public) -\(removed, privacy: .public)")
    }

    /// Ekranlar değişmese de tüm pencereleri içerik fabrikasından yeniden kurar (ör. söz stili değişti, pencere boyu
    /// stile bağlı). Yeni pencereler önce öne alınır, eskiler sonra kapanır.
    public func reloadContent() {
        screens.removeAll()
        rebuild()
    }

    public func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible && panels.isEmpty { rebuild() }
        for panel in panels.values.joined() {
            if visible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        }
    }

    /// Pencereleri kapatır ve ekran değişimi gözlemini bırakır. (Yönetici bırakılmadan önce çağrılır; `isolated
    /// deinit` macOS 15.4+ çalışma zamanı ister, alt sınır 14.2.)
    public func tearDown() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for id in Array(panels.keys) { removePanels(for: id) }
        isVisible = false
    }

    /// Tüm pencereler (testler ve teşhis).
    public var allPanels: [OverlayPanel] { Array(panels.values.joined()) }

    private func removePanels(for id: CGDirectDisplayID) {
        screens.removeValue(forKey: id)
        guard let existing = panels.removeValue(forKey: id) else { return }
        for panel in existing { panel.close() }
        onScreenRemoved?(id)
    }
}

/// Katman penceresi: odak almaz, tıklanamaz, saydam.
public final class OverlayPanel: NSPanel {
    /// Pencerenin ait olduğu ekranın çerçevesi (yeniden kurulumda değişim tespiti için).
    public let screenFrame: CGRect

    public init(frame: CGRect, screenFrame: CGRect, level: NSWindow.Level) {
        self.screenFrame = screenFrame
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
        setFrame(frame, display: false)
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    // Erişilebilirlik ağacından gizli (docs/ui_ux_brief.md §10): ışık şeritleri ve söz katmanı VoiceOver'da içeriği boş
    // "sistem iletişim kutusu" olarak görünüyordu (M7-T7 elle test bulgusu).
    override public func isAccessibilityElement() -> Bool { false }
    override public func accessibilityChildren() -> [Any]? { [] }
    override public func accessibilityRole() -> NSAccessibility.Role? { .unknown }
}

extension NSScreen {
    /// `CGDirectDisplayID` (ekranın kalıcı kimliği bu oturumda).
    public var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
