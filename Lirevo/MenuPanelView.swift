// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import SwiftUI

/// Menü çubuğu paneli. Şimdi çalıyor bölümü M2-T8; sahneler, hızlı geçişler ve söz stili M7-T2'de eklenir
/// (docs/ui_ux_brief.md §4).
struct MenuPanelView: View {
    let appInfo: AppInfo
    let status: SystemStatusModel
    let nowPlaying: NowPlayingModel

    @Environment(\.openWindow) private var openWindow

    /// docs/ui_ux_brief.md §4: 340 pt genişlik.
    static let width: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if status.needsAttention {
                attentionStrip
            }
            header
            Divider()
            if nowPlaying.item != nil {
                NowPlayingSection(model: nowPlaying)
            } else {
                emptyState
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .task { await status.refresh() }
    }

    /// docs/ui_ux_brief.md §4: bir alt sistem `unavailable` ise tek satırlık sarı şerit.
    private var attentionStrip: some View {
        Button(action: openSystemStatus) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text("Something isn't working fully. Click for details.")
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.black)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Color.yellow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("panel.attention")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: appInfo.name)
                .font(.headline)
            Spacer()
            Text(verbatim: appInfo.version)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Open a song in Spotify or Music.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("panel.emptyState")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 14)
    }

    private var footer: some View {
        HStack {
            Button("System Status", action: openSystemStatus)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("panel.systemStatus")
            #if DEBUG
            Button {
                NSApplication.shared.activate()
                openWindow(id: AudioDebugView.windowID)
            } label: {
                Text(verbatim: "Audio Debug")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("panel.audioDebug")
            #endif
            Spacer()
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("q")
            .accessibilityIdentifier("panel.quit")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func openSystemStatus() {
        // LSUIElement uygulamada pencerenin öne gelmesi için uygulamayı etkinleştir.
        NSApplication.shared.activate()
        openWindow(id: SystemStatusView.windowID)
    }
}
