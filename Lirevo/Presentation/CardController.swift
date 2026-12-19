// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import NowPlaying
import Observation
import os
import Palette
import Presentation
import Rendering
import SwiftUI

/// Kart ayarları (sahnedeki `card`; ayar arayüzü M7-T3 gelene kadar `defaults`).
struct CardSettings: Equatable {
    static let showKey = "card.show"
    static let positionKey = "card.position"
    static let sizeKey = "card.size"
    static let controlsKey = "card.controls"

    enum Position: String { case bottomCenter, bottomLeft, bottomRight }

    var show = CardVisibility.lockedAndStage
    var position = Position.bottomCenter
    var size = GlassCardView.Size.compact
    var controls = true

    init() {}

    init(defaults: UserDefaults) {
        show = defaults.string(forKey: Self.showKey).flatMap(CardVisibility.init(rawValue:)) ?? .lockedAndStage
        position = defaults.string(forKey: Self.positionKey).flatMap(Position.init(rawValue:)) ?? .bottomCenter
        size = defaults.string(forKey: Self.sizeKey).flatMap(GlassCardView.Size.init(rawValue:)) ?? .compact
        controls = (defaults.object(forKey: Self.controlsKey) as? Bool) ?? true
    }

    /// Ekranın alt kenarından 48 pt yukarıda, yatayda konuma göre (24 pt kenar boşluğu).
    /// `lockScreen`: kilit ekranında alt orta macOS'un parola alanı; kart sol alt köşeye geçer (M9 elle test).
    func frame(in screen: CGRect, lockScreen: Bool = false) -> CGRect {
        let dims = size.dimensions
        let position = lockScreen && position == .bottomCenter ? .bottomLeft : position
        let x: CGFloat = switch position {
        case .bottomCenter: screen.midX - dims.width / 2
        case .bottomLeft: screen.minX + 24
        case .bottomRight: screen.maxX - dims.width - 24
        }
        return CGRect(x: x, y: screen.minY + 48, width: dims.width, height: dims.height)
    }
}

/// Cam kartın içeriği ve kontrolleri (M7-T1): masaüstünde ayrı, tıklanabilir panel; Sahne Modu'nda sahnenin içinde.
@MainActor
final class CardController {
    private let nowPlaying: NowPlayingModel
    private let defaults: UserDefaults
    private var panel: NSPanel?
    private(set) var settings: CardSettings
    /// Görünürlük kuralı masaüstünde karta izin veriyor mu (`VisibilityOutput.card`, Sahne Modu dışında).
    var allowed = false { didSet { if allowed != oldValue { update() } } }
    private let logger = Log.logger(.presentation)

    init(nowPlaying: NowPlayingModel, defaults: UserDefaults = .standard) {
        self.nowPlaying = nowPlaying
        self.defaults = defaults
        settings = CardSettings(defaults: defaults)
    }

    /// Ayarları yeniden okur; değiştiyse paneli yeniden kurar.
    func reloadSettings() {
        let new = CardSettings(defaults: defaults)
        guard new != settings else { return }
        settings = new
        panel?.orderOut(nil)
        panel = nil
        update()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Kart penceresi (kilit ekranı alanına taşımak için, M9-T4).
    var window: NSWindow? { panel }

    /// Kilit ekranında kart salt bilgi: düğmeler gizli ve tıklama almaz (M9-T4). Kilitliyken düğmeye basmak macOS'un
    /// parola uyarısını açıyordu (M9 elle test); kart yeniden kurulur.
    var onLockScreen = false {
        didSet {
            presence.onLockScreen = onLockScreen
            if onLockScreen != oldValue, panel != nil { rebuildPanel() }
        }
    }
    /// Sahne görünümü kartı kilit ekranında parola alanından uzağa alır (gözlemlenir).
    let presence = LockScreenPresence()

    /// Kilit açılınca: kilit ekranı alanındaki panel bırakılır, gerekirse masaüstünde yenisi kurulur.
    func rebuildPanel() {
        panel?.orderOut(nil)
        panel = nil
        update()
    }

    private func update() {
        if allowed {
            let panel = panel ?? makePanel()
            panel.ignoresMouseEvents = onLockScreen
            self.panel = panel
            if let screen = NSScreen.screens.first {
                panel.setFrame(settings.frame(in: screen.frame, lockScreen: onLockScreen), display: true)
            }
            panel.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = CardPanel(contentRect: CGRect(origin: .zero, size: settings.size.dimensions),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        // VoiceOver: başlıksız panel "içeriği boş sistem iletişim kutusu" olarak okunmasın (M7-T7).
        panel.setAccessibilityTitle(String(localized: "Now playing"))
        panel.setAccessibilitySubrole(.floatingWindow)
        let view = NSHostingView(rootView: CardContent(controller: self, nowPlaying: nowPlaying, settings: settings,
                                                       interactive: !onLockScreen))
        view.sizingOptions = []
        panel.contentView = view
        return panel
    }

    func send(_ command: GlassCardView.Command) {
        switch command {
        case .previous: nowPlaying.send(.previous)
        case .playPause: nowPlaying.send(.playPause)
        case .next: nowPlaying.send(.next)
        }
    }
}

/// Kart kilit ekranında mı (Sahne görünümü için gözlemlenir).
@MainActor
@Observable
final class LockScreenPresence {
    var onLockScreen = false
}

private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

/// Kartı `NowPlayingModel`'den kurar (masaüstü ve Sahne Modu ortak).
struct CardContent: View {
    let controller: CardController
    let nowPlaying: NowPlayingModel
    let settings: CardSettings
    /// Etkileşimsizken (Sahne Modu, kilit ekranı) düğmeler hiç gösterilmez: fare hareketi sahneyi kapatır, kilitliyken
    /// basmak parola ister (M9 elle test).
    var interactive = true

    var body: some View {
        if let item = nowPlaying.item {
            GlassCardView(
                content: .init(title: item.title, artist: item.artist, artwork: nowPlaying.artwork, isPlaying: nowPlaying.state == .playing),
                size: settings.size, showsControls: settings.controls && interactive, interactive: interactive,
                highlight: Self.color(nowPlaying.palette?.highlight) ?? Color(red: 1, green: 0.42, blue: 0.6),
                tint: Self.color(nowPlaying.palette?.rimPrimary) ?? .clear,
                progress: { nowPlaying.progress() },
                onCommand: { controller.send($0) })
        }
    }

    static func color(_ c: OKLab?) -> Color? {
        guard let c else { return nil }
        let s = c.clampedToSRGB().sRGB
        return Color(.sRGB, red: s.x, green: s.y, blue: s.z, opacity: 1)
    }
}
