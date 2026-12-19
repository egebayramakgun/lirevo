// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import LockScreenBridge
import SwiftUI

/// Ayarlar > Gelişmiş > Deneysel (M9-T5, docs/app_flow.md §7): kilit ekranında göster.
///
/// Açmadan önce uyarı (macOS güncellemelerinde çalışmayabilir; kilitli ekrana bakan herkes görür). Sonra öz-test;
/// sonuç altta. Olmuyorsa Sahne Modu önerilir.
struct LockScreenSection: View {
    let activation: LockScreenActivation
    let openStage: @MainActor () -> Void
    let disable: @MainActor () -> Void
    @State private var confirming = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { activation.state == .enabled || activation.state == .testing },
                set: { on in
                    if on { confirming = true } else { disable() }
                })) {
                Text("Show on the lock screen")
            }
            .disabled(activation.state == .testing)
            .accessibilityIdentifier("settings.lockScreen.toggle")
            status
            Text("On battery, macOS turns the display off shortly after locking; the layer shows while the display is on.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Experimental")
        }
        .alert(Text("Show on the lock screen?"), isPresented: $confirming) {
            Button("Turn On") { Task { await activation.enable() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This uses parts of macOS that Apple doesn't document, so it may stop working after a macOS update. Anyone who looks at your locked screen will see the song, lyrics and card.")
        }
    }

    @ViewBuilder private var status: some View {
        switch activation.state {
        case .off:
            EmptyView()
        case .testing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").font(.caption)
            }
        case .enabled:
            Text("On. Try it: lock your Mac with ⌃⌘Q.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case let .unavailable(verdict):
            unavailable(Self.message(for: verdict))
        case .failed:
            unavailable(Text("The self-test failed on this version of macOS, so the layer stays off."))
        }
    }

    private func unavailable(_ message: Text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            message.font(.caption).foregroundStyle(.orange)
            HStack {
                Text("Stage Mode shows the same scene full screen.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open Stage Mode") { openStage() }
                    .controlSize(.small)
            }
        }
        .accessibilityIdentifier("settings.lockScreen.unavailable")
    }

    static func message(for verdict: LockScreenEligibility.Verdict) -> Text {
        switch verdict {
        case .eligible:
            Text(verbatim: "")
        case let .osNotVerified(build):
            Text("Not tested on this version of macOS (\(build)) yet.")
        case .disabledRemotely:
            Text("Turned off remotely for this version of macOS or \(AppInfo.current.name).")
        case .unsupported:
            Text("This version of macOS doesn't provide what the layer needs.")
        case .probeFailed:
            Text("The self-test failed on this version of macOS, so the layer stays off.")
        }
    }
}
