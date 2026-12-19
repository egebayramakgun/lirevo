// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import os
import Presentation
import Rendering
import SwiftUI

/// Sahne Modu (M6-T7, docs/app_flow.md §8, docs/ui_ux_brief.md §7.4): her ekranda tam ekran opak pencere; arkada
/// bulanık ve karartılmış kapak (yavaş Ken Burns), ana ekranda büyük sözler. Işık kendi katmanında üstte kalır
/// (sahne penceresi ışığın bir altında). Kart M7'de.
///
/// - Açılış 400 ms karartmayla, kapanış 250 ms. Herhangi bir tuş, tıklama ya da 8 pt üzeri fare hareketi kapatır.
/// - Kilit değildir: ilk açılışta bir kez "uzaklaşacaksan ⌃⌘Q" bilgisi; her açılışta 2 sn sonra 3 sn çıkış ipucu.
@MainActor
final class StageController {
    static let infoShownKey = "stage.infoShown"
    static let idleMinutesKey = "stage.idleMinutes"
    /// Işığın (`.screenSaver − 1`) altında, diğer her şeyin üstünde.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 2)
    /// Fare bu kadar uzaklaşınca kapanır. Belgede 8 pt'ydi; trackpad'deki küçük kıpırdamalar bile kapatıyordu
    /// (M6-T7 elle test bulgusu), 48 pt'ye çıkarıldı.
    static let exitDistance: CGFloat = 48

    private(set) var isActive = false
    /// Açılıp kapandı (görünürlük kuralına bildirilir).
    var onActiveChange: (@MainActor (Bool) -> Void)?

    private let lyrics: LyricsPresentationModel
    private let nowPlaying: NowPlayingModel
    private let card: CardController?
    private let defaults: UserDefaults
    private var windows: [NSWindow] = []
    private var monitors: [Any] = []
    private var startMouse: CGPoint?
    private var idleTask: Task<Void, Never>?
    private let logger = Log.logger(.presentation)

    init(lyrics: LyricsPresentationModel, nowPlaying: NowPlayingModel, card: CardController? = nil, defaults: UserDefaults = .standard) {
        self.lyrics = lyrics
        self.nowPlaying = nowPlaying
        self.card = card
        self.defaults = defaults
    }

    func toggle() { isActive ? close() : open() }

    /// Sahne pencereleri (kilit ekranı alanına taşımak için, M9-T4).
    var allWindows: [NSWindow] { windows }

    func open() {
        guard !isActive else { return }
        isActive = true
        let showInfo = !defaults.bool(forKey: Self.infoShownKey)
        defaults.set(true, forKey: Self.infoShownKey)
        logger.notice("Sahne Modu açıldı")
        let screens = NSScreen.screens
        for (i, screen) in screens.enumerated() {
            let isMain = i == 0
            let window = StageWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.setFrame(screen.frame, display: false)
            window.level = Self.level
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.sharingType = .none
            window.alphaValue = 0
            window.setAccessibilityTitle(String(localized: "Stage Mode"))
            // Sahne Modu'nda yazı ekran yüksekliğinin %7'si (L); S/M/XL aynı oranda küçülür/büyür (M7-T3).
            let font = screen.frame.height * 0.07 * lyrics.appearance.fontSize / 44
            var appearance = LyricsAppearance(fontSize: font, maxWidth: screen.frame.width * 0.7, scrimOpacity: 0,
                                              fontFamily: lyrics.appearance.fontFamily, fontWeight: lyrics.appearance.fontWeight)
            appearance.reduceMotion = lyrics.appearance.reduceMotion
            let cardSettings = CardSettings(defaults: defaults)
            window.contentView = NSHostingView(rootView: StageView(
                nowPlaying: nowPlaying, lyrics: isMain ? lyrics : nil, appearance: appearance, showInfo: isMain && showInfo,
                card: isMain && cardSettings.show != .never ? card : nil, cardSettings: cardSettings))
            window.orderFrontRegardless()
            windows.append(window)
        }
        windows.first?.makeKey()
        NSApp.activate()
        NSCursor.setHiddenUntilMouseMoves(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.4
            for window in windows { window.animator().alphaValue = 1 }
        }
        startMouse = NSEvent.mouseLocation
        installMonitors()
        onActiveChange?(true)
    }

    func close() {
        guard isActive else { return }
        isActive = false
        logger.notice("Sahne Modu kapandı")
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let closing = windows
        windows = []
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            for window in closing { window.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated { closing.forEach { $0.orderOut(nil) } }
        })
        onActiveChange?(false)
    }

    /// Açık pencere sayısı (testler).
    var windowCount: Int { windows.count }

    private func installMonitors() {
        let keys: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let local = NSEvent.addLocalMonitorForEvents(matching: keys.union(moves), handler: { [weak self] event in
            // ⌃⌘Q yutulmaz: Apple menüsündeki "Ekranı Kilitle" kısayolu olarak sisteme ulaşmalı (yoksa kilitlenmiyordu).
            if event.type == .keyDown, StageController.isLockShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                return event
            }
            MainActor.assumeIsolated { self?.handle(event) }
            return keys.contains(NSEvent.EventTypeMask(type: event.type)) ? nil : event
        }) { monitors.append(local) }
        // Uygulama öne geçemezse: fare olayları genel izleyiciden (tuşlar için Erişilebilirlik izni gerekir, istenmez).
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .mouseMoved], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) { monitors.append(global) }
    }

    func handle(_ event: NSEvent) {
        // ⌃⌘Q (Mac'i kilitle) sahneyi kapatmaz: sahne kilit ekranında sürsün (M9 elle test).
        if event.type == .keyDown, Self.isLockShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags) { return }
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            mouseMoved(to: NSEvent.mouseLocation)
        default:
            close()
        }
    }

    /// Sistem kilit kısayolu: ⌃⌘Q.
    static func isLockShortcut(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 12 && modifiers.intersection(.deviceIndependentFlagsMask).isSuperset(of: [.control, .command])
    }

    /// Fare açılıştaki konumdan 8 pt'den fazla uzaklaşınca kapanır (küçük titremeler kapatmaz).
    func mouseMoved(to point: CGPoint) {
        guard let start = startMouse else { startMouse = point; return }
        if hypot(point.x - start.x, point.y - start.y) > Self.exitDistance { close() }
    }

    /// Testler: açılış konumunu belirler.
    func setStartMouse(_ point: CGPoint) { startMouse = point }

    /// Pencereler (testler).
    var stageWindows: [NSWindow] { windows }

    /// "X dk boşta kalınca Sahne Modu" (`stage.idleMinutes`, 0 = kapalı): çalarken kullanıcı girdisi yoksa açar.
    func startIdleTrigger(isPlaying: @escaping @MainActor () -> Bool) {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self else { return }
                let minutes = self.defaults.integer(forKey: Self.idleMinutesKey)
                guard minutes > 0, !self.isActive, isPlaying() else { continue }
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
                if idle >= Double(min(minutes, 30)) * 60 {
                    self.logger.notice("Sahne Modu: \(minutes, privacy: .public) dk boşta")
                    self.open()
                }
            }
        }
    }

    func stop() {
        idleTask?.cancel()
        close()
    }
}

/// Anahtar olabilen kenarsız pencere (tuşlar sahneye gelsin).
private final class StageWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Sahne içeriği: bulanık kapak zemin, ana ekranda sözler, ipuçları.
struct StageView: View {
    let nowPlaying: NowPlayingModel
    let lyrics: LyricsPresentationModel?
    let appearance: LyricsAppearance
    let showInfo: Bool
    /// Kart (M7-T1): ana ekranda, alt ortada. Sahne fare hareketiyle kapandığı için kontroller salt bilgi.
    var card: CardController?
    var cardSettings = CardSettings()

    @State private var zoomed = false
    @State private var hint = false
    @State private var info = false

    var body: some View {
        ZStack {
            // Kapak pencere boyutuna sabitlenir: "doldur" kipindeki görsel yerleşimi büyütürse sözler ortadan kayar ve
            // alt köşedeki yazılar ekran dışına düşer (M6-T7 elle test bulgusu).
            GeometryReader { geo in
                ZStack {
                    Color.black
                    if let artwork = nowPlaying.artwork {
                        Image(nsImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 80, opaque: true)
                            .scaleEffect(zoomed ? 1.04 : 1.0)
                            .clipped()
                            .overlay(Color.black.opacity(0.7))
                            .transition(.opacity)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            if let lyrics {
                LyricsOverlayView(model: lyrics, appearance: appearance)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // İpuçları alt ortada, okunur boyda ve koyu bir kapsül üstünde (köşede %50 opak 11 pt fark edilmiyordu,
            // M6-T7 elle test).
            if let card {
                // Kilit ekranında alt orta macOS'un parola alanı: kart sol alta geçer (M9 elle test).
                let aside = card.presence.onLockScreen
                VStack {
                    Spacer()
                    HStack {
                        CardContent(controller: card, nowPlaying: nowPlaying, settings: cardSettings, interactive: false)
                        if aside { Spacer() }
                    }
                    .padding(.leading, aside ? 48 : 0)
                    .padding(.bottom, 48)
                }
            }
            VStack {
                Spacer()
                Group {
                    if info {
                        Text("Stage Mode isn't a lock. If you step away, press ⌃⌘Q.")
                    } else if hint {
                        Text("Press any key to exit")
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Capsule().fill(.black.opacity(0.55)))
                .transition(.opacity)
                .padding(.bottom, card == nil ? 56 : 48 + cardSettings.size.dimensions.height + 20)
            }
            .animation(.easeInOut(duration: 0.3), value: hint)
            .animation(.easeInOut(duration: 0.3), value: info)
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("stage")
        .task {
            if !appearance.reduceMotion {
                withAnimation(.easeInOut(duration: 30).repeatForever(autoreverses: true)) { zoomed = true }
            }
            if showInfo {
                info = true
                try? await Task.sleep(for: .seconds(7))
                info = false
            }
            try? await Task.sleep(for: .seconds(1.5))
            hint = true
            try? await Task.sleep(for: .seconds(4))
            hint = false
        }
    }
}
