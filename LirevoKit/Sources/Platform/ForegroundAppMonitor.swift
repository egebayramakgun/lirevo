// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core

/// Ön plan uygulaması değişti ya da tam ekran durumu değişti (docs/backend_schema.md §6 `foregroundAppChanged`).
public struct ForegroundAppChanged: BusEvent, Equatable {
    public let bundleID: String?
    public let isFullscreen: Bool
    public init(bundleID: String?, isFullscreen: Bool) {
        self.bundleID = bundleID
        self.isFullscreen = isFullscreen
    }
}

/// Otomatik gizleme kuralları (docs/backend_schema.md §3 `autoHide.*`, docs/ui_ux_brief.md §6.7). Saf.
///
/// - Görüntülü görüşme: uygulama ön plandayken (tarayıcı sekmeleri ayırt edilemez, tarayıcı için kural yok).
/// - Sunum: sunum uygulaması tam ekrandayken (düzenlerken değil).
/// - Tam ekran: herhangi bir uygulama tam ekrandayken (Lirevo'nun kendisi hariç).
/// - Özel liste: uygulama ön plandayken.
public struct AutoHideRules: Sendable, Equatable {
    public static let fullscreenKey = "autoHide.fullscreen"
    public static let videoCallKey = "autoHide.videoCall"
    public static let presentationKey = "autoHide.presentation"
    public static let customKey = "autoHide.customBundleIds"

    public static let videoCallApps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime",
        "com.cisco.webexmeetingsapp", "Cisco-Systems.Spark", "com.webex.meetingmanager",
    ]
    public static let presentationApps: Set<String> = [
        "com.apple.iWork.Keynote", "com.microsoft.Powerpoint", "com.apple.Preview",
    ]

    public var fullscreen = true
    public var videoCall = true
    public var presentation = true
    public var customBundleIDs: Set<String> = []

    public init(fullscreen: Bool = true, videoCall: Bool = true, presentation: Bool = true, customBundleIDs: Set<String> = []) {
        self.fullscreen = fullscreen
        self.videoCall = videoCall
        self.presentation = presentation
        self.customBundleIDs = customBundleIDs
    }

    public init(defaults: UserDefaults) {
        fullscreen = (defaults.object(forKey: Self.fullscreenKey) as? Bool) ?? true
        videoCall = (defaults.object(forKey: Self.videoCallKey) as? Bool) ?? true
        presentation = (defaults.object(forKey: Self.presentationKey) as? Bool) ?? true
        customBundleIDs = Set(defaults.stringArray(forKey: Self.customKey) ?? [])
    }

    /// Gizleme nedeni; gizlenmiyorsa `nil`. `ownBundleID`: Lirevo'nun kendisi (Sahne Modu tam ekrandır).
    public func reason(bundleID: String?, isFullscreen: Bool, ownBundleID: String?) -> String? {
        guard let bundleID, bundleID != ownBundleID else { return nil }
        if customBundleIDs.contains(bundleID) { return "custom" }
        if videoCall, Self.videoCallApps.contains(bundleID) { return "videoCall" }
        if presentation, isFullscreen, Self.presentationApps.contains(bundleID) { return "presentation" }
        if fullscreen, isFullscreen { return "fullscreen" }
        return nil
    }
}

/// Ön plan uygulaması ve tam ekran durumu (docs/trd.md §4.8, M6-T6). Etkinleşme bildirimi + tam ekrana geçiş
/// etkinleşme olmadan da olduğu için saniyede bir yoklama. Tam ekran: ön plan uygulamasının normal katmandaki
/// bir penceresi bir ekranı kaplıyor mu (`CGWindowListCopyWindowInfo` sınırları; pencere adı okunmaz, ekran kaydı
/// izni gerekmez).
@MainActor
public final class ForegroundAppMonitor {
    public private(set) var current = ForegroundAppChanged(bundleID: nil, isFullscreen: false)
    /// Lirevo dışındaki son ön plan uygulaması (Kestirmeler eylemi Lirevo'yu öne aldığında odağı geri vermek için).
    public private(set) var lastOtherApp: NSRunningApplication?
    private let eventBus: EventBus
    private var observer: (any NSObjectProtocol)?
    private var spaceObserver: (any NSObjectProtocol)?
    private var pollTask: Task<Void, Never>?
    private let logger = Log.logger(.platform)

    public init(eventBus: EventBus) { self.eventBus = eventBus }

    public func start() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // Tam ekrana giriş/çıkış ayrı bir Space'e geçiştir: yoklamayı beklemeden hemen ölç.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.refresh()
            }
        }
    }

    public func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        confirmTask?.cancel()
        confirmTask = nil
        pollTask?.cancel()
        pollTask = nil
    }

    /// Tam ekran durumu bu kadar süre aynı kalmadan yayınlanmaz: tam ekrana geçiş ve çıkış animasyonunda pencere
    /// bir anlığına ekranı kaplar (M6-T6 elle test bulgusu: geçişte ~1 sn yanlış gizleme). Tam ekrandan çıkış daha
    /// kısa beklenir: çıkış animasyonundaki tam boy pencere zaten "tam ekran" okunur, yanlış gösterme olmaz.
    public static let fullscreenSettle: Duration = .milliseconds(600)
    public static let windowedSettle: Duration = .milliseconds(250)
    private var confirmTask: Task<Void, Never>?

    public func refresh() {
        let app = NSWorkspace.shared.frontmostApplication
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { lastOtherApp = app }
        let fullscreen = app.map { Self.hasFullscreenWindow(pid: $0.processIdentifier) } ?? false
        let state = ForegroundAppChanged(bundleID: app?.bundleIdentifier, isFullscreen: fullscreen)
        guard state != current else {
            confirmTask?.cancel()
            confirmTask = nil
            return
        }
        // Uygulama değişti ve tam ekran değil: hemen. Tam ekran değişimi: kısa süre sonra yeniden ölç, aynıysa yayınla.
        if state.bundleID != current.bundleID, !fullscreen {
            confirmTask?.cancel()
            confirmTask = nil
            set(state)
            return
        }
        guard confirmTask == nil else { return }
        let settle = fullscreen ? Self.fullscreenSettle : Self.windowedSettle
        confirmTask = Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled, let self else { return }
            self.confirmTask = nil
            let app = NSWorkspace.shared.frontmostApplication
            let again = ForegroundAppChanged(bundleID: app?.bundleIdentifier,
                                             isFullscreen: app.map { Self.hasFullscreenWindow(pid: $0.processIdentifier) } ?? false)
            if again == state { self.set(again) } else { self.refresh() }
        }
    }

    /// Bildirimden ya da testten; aynı durum tekrar yayınlanmaz.
    public func set(_ state: ForegroundAppChanged) {
        guard state != current else { return }
        current = state
        logger.info("Ön plan: \(state.bundleID ?? "-", privacy: .public), tam ekran \(state.isFullscreen, privacy: .public)")
        eventBus.publish(state)
    }

    /// Tam ekran ölçütü (Quartz koordinatı, sol üst köken). Ölçülen (M6-T6, MacBook Pro çentikli 1728×1117):
    /// tam ekran Safari `(0, 33, 1728, 1084)`: çentik ve menü şeridinin (33 pt) altından başlar, alt kenara iner.
    /// Geçiş animasyonunda bir an `(0, 0, 1728, 1117)`.
    ///
    /// Ölçüt: tam genişlik, alt kenara kadar, üst kenar en çok `çentik + topAllowance`. Büyütülmüş (zoom) pencere de
    /// menünün altından başlar ama Dock'un (gizliyse tetik şeridinin) üstünde biter; alt kenar ayırt eder.
    static let topAllowance: CGFloat = 8

    /// Ekran dikdörtgeni (Quartz) ve üst kenar sınırı.
    static func fullscreenAreas() -> [(screen: CGRect, maxTop: CGFloat)] {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { screen in
            let f = screen.frame
            let rect = CGRect(x: f.minX, y: mainHeight - f.maxY, width: f.width, height: f.height)
            return (rect, rect.minY + screen.safeAreaInsets.top + topAllowance)
        }
    }

    /// Pencere ekranı tam ekran ölçütüyle kaplıyor mu (0,5 pt tolerans).
    static func covers(_ window: CGRect, screen: CGRect, maxTop: CGFloat) -> Bool {
        window.minX <= screen.minX + 0.5 && window.maxX >= screen.maxX - 0.5
            && window.maxY >= screen.maxY - 0.5 && window.minY <= maxTop
    }

    static func hasFullscreenWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return false }
        let areas = fullscreenAreas()
        for window in list {
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            if areas.contains(where: { covers(bounds, screen: $0.screen, maxTop: $0.maxTop) }) { return true }
        }
        return false
    }
}
