// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Presentation
import SwiftUI

/// Menü çubuğu paneli. Şimdi çalıyor bölümü M2-T8; sahneler, hızlı geçişler ve söz stili M7-T2'de eklenir
/// (docs/ui_ux_brief.md §4).
struct MenuPanelView: View {
    let appInfo: AppInfo
    let status: SystemStatusModel
    let nowPlaying: NowPlayingModel
    let lyrics: LyricsMenuState
    var visibility: VisibilityCoordinator?
    var stage: StageController?
    var scenes: MenuSceneState?
    var lockScreen: LockScreenActivation?
    var remoteNotice: RemoteNotice?

    @Environment(\.openWindow) private var openWindow

    /// docs/ui_ux_brief.md §4: 340 pt genişlik.
    static let width: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if status.needsAttention {
                attentionStrip
            }
            header
            if let visibility, visibility.policy.panicHidden {
                PanicRow(visibility: visibility)
            }
            if let lockScreen, lockScreen.fallbackNotice {
                LockScreenFallbackRow(activation: lockScreen)
            }
            if let remoteNotice, let text = remoteNotice.message {
                RemoteNoticeRow(notice: remoteNotice, text: text)
            }
            Divider()
            if nowPlaying.item != nil {
                NowPlayingSection(model: nowPlaying)
                LyricsStatusRow(state: lyrics)
            } else {
                emptyState
            }
            if let scenes {
                Divider()
                MenuSceneSection(state: scenes, palette: nowPlaying.palette)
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
            Button("Settings…") {
                NSApplication.shared.activate()
                openWindow(id: SettingsView.windowID)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",")
            .accessibilityIdentifier("panel.settings")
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

/// Söz durumu satırı (M5-T15, docs/app_flow.md §3): yalnız söz gösterilemediğinde.
struct LyricsStatusRow: View {
    let state: LyricsMenuState

    var body: some View {
        if let content {
            HStack(spacing: 8) {
                Image(systemName: content.icon)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(content.text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let action = content.action {
                    Button(action.label, action: action.run)
                        .controlSize(.small)
                        .accessibilityIdentifier("panel.lyrics.action")
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("panel.lyrics.status")
        }
    }

    private struct Action {
        let label: LocalizedStringKey
        let run: () -> Void
    }

    private var content: (icon: String, text: LocalizedStringKey, action: Action?)? {
        if state.importFailed {
            return ("exclamationmark.triangle", "Couldn't copy the lyrics file.", Action(label: "Add file…", run: state.onAddFile))
        }
        switch state.status {
        case .none: return nil
        case .notFound:
            return ("text.badge.xmark", "No lyrics found for this song.", Action(label: "Add file…", run: state.onAddFile))
        case .unreachable:
            return ("wifi.slash", "Lyrics couldn't be reached right now.", nil)
        case .importing:
            return ("arrow.triangle.2.circlepath", "Looking for lyrics…", nil)
        case let .unsynced(showing):
            return ("text.alignleft", "Only unsynced lyrics for this song.",
                    showing ? Action(label: "Hide", run: { state.onShowUnsynced(false) })
                            : Action(label: "Show anyway", run: { state.onShowUnsynced(true) }))
        }
    }
}

/// Son kilitte kilit ekranı katmanı açılamadı (M9-T5): tek seferlik, kapatılabilir.
struct LockScreenFallbackRow: View {
    let activation: LockScreenActivation

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.trianglebadge.exclamationmark")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("The lock screen layer couldn't open during the last lock.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("OK") { activation.fallbackNotice = false }
                .controlSize(.small)
                .accessibilityIdentifier("panel.lockScreenFallback.dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityIdentifier("panel.lockScreenFallback")
    }
}

/// Panik gizle açıkken (M6-T6): ışık ve sözler gizli; düğme ya da ⌃⌥⌘H geri açar.
struct PanicRow: View {
    let visibility: VisibilityCoordinator

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Hidden. Press ⌃⌥⌘H to show again.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Show") { visibility.togglePanic() }
                .controlSize(.small)
                .accessibilityIdentifier("panel.panic.show")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityIdentifier("panel.panic")
    }
}
