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
    private let eventBus: EventBus
    private var observer: (any NSObjectProtocol)?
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
        confirmTask?.cancel()
        confirmTask = nil
        pollTask?.cancel()
        pollTask = nil
    }

    /// Tam ekran durumu bu kadar süre aynı kalmadan yayınlanmaz: tam ekrana geçiş ve çıkış animasyonunda pencere
    /// bir anlığına ekranı kaplar (M6-T6 elle test bulgusu: geçişte ~1 sn yanlış gizleme).
    public static let fullscreenSettle: Duration = .milliseconds(900)
    private var confirmTask: Task<Void, Never>?

    public func refresh() {
        let app = NSWorkspace.shared.frontmostApplication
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
        confirmTask = Task { [weak self] in
            try? await Task.sleep(for: Self.fullscreenSettle)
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

    /// Tam ekran alanı (Quartz koordinatı, sol üst köken): çentikli ekranlarda tam ekran pencere çentik şeridini
    /// (`safeAreaInsets.top`) kaplamaz (M6-T6 elle test bulgusu: Safari tam ekranı algılanmıyordu). Büyütülmüş
    /// (zoom) pencere menü çubuğunun altından ve Dock'un üstünden başlar; üst ve alt kenar bu yüzden ayırt eder.
    static func fullscreenAreas() -> [CGRect] {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { screen in
            let f = screen.frame
            let top = screen.safeAreaInsets.top
            return CGRect(x: f.minX, y: mainHeight - f.maxY + top, width: f.width, height: f.height - top)
        }
    }

    /// Pencere bir tam ekran alanını kaplıyor mu (0,5 pt tolerans).
    static func covers(_ window: CGRect, _ area: CGRect) -> Bool {
        window.minX <= area.minX + 0.5 && window.maxX >= area.maxX - 0.5
            && window.minY <= area.minY + 0.5 && window.maxY >= area.maxY - 0.5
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
            if areas.contains(where: { covers(bounds, $0) }) { return true }
        }
        return false
    }
}
