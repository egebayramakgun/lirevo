// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import SwiftUI

/// Menü çubuğu uygulaması. Dock ikonu yoktur (`LSUIElement = YES`, docs/prd.md F-01).
@main
struct LirevoApp: App {
    @State private var environment = AppEnvironment()

    var body: some Scene {
        MenuBarExtra {
            MenuPanelView(appInfo: environment.appInfo, status: environment.systemStatus, nowPlaying: environment.nowPlayingModel,
                          lyrics: environment.lyricsOverlay.menu, visibility: environment.visibility,
                          stage: environment.stage, scenes: environment.menuScenes)
        } label: {
            // Geçici simge: nihai şablon görsel docs/ui_ux_brief.md §2 ile M7-T2'de gelir.
            Image(systemName: "music.note")
                .accessibilityLabel(Text(verbatim: environment.appInfo.name))
        }
        .menuBarExtraStyle(.window)

        Window(Text("System Status"), id: SystemStatusView.windowID) {
            SystemStatusView(
                model: environment.systemStatus,
                showsSampleNotice: environment.usesSampleServices,
                action: { environment.statusAction(for: $0) },
                detail: { environment.statusDetail(for: $0) },
                monitor: environment.analysisMonitor
            )
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // Ayarlar (M7-T3): ⌘, menü panelinden açılır.
        Window(Text("Settings"), id: SettingsView.windowID) {
            if let settings = environment.settings {
                SettingsView(model: settings)
            }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        #if DEBUG
        Window(Text(verbatim: "Audio Analysis"), id: AudioDebugView.windowID) {
            AudioDebugView(monitor: environment.analysisMonitor)
        }
        .defaultPosition(.center)
        #endif
    }
}
