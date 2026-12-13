// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Onboarding penceresini açar (ilk açılışta ya da Ayarlar > Gelişmiş'ten). 640×480, başlık çubuğu gizli, ortada.
@MainActor
final class OnboardingController {
    private var window: NSWindow?
    private let makeModel: @MainActor (_ close: @escaping @MainActor () -> Void) -> OnboardingModel

    init(makeModel: @escaping @MainActor (_ close: @escaping @MainActor () -> Void) -> OnboardingModel) {
        self.makeModel = makeModel
    }

    var isShowing: Bool { window?.isVisible ?? false }

    func show() {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let model = makeModel { [weak self] in self?.close() }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OnboardingView(model: model))
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() {
        window?.close()
        window = nil
    }
}
