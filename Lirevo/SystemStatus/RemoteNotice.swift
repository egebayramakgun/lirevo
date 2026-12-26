// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation
import SwiftUI

/// Uzaktan kapatma dosyasındaki kısa mesaj (M8-T3): kapatılınca aynı mesaj bir daha gösterilmez.
@MainActor
@Observable
final class RemoteNotice {
    static let dismissedKey = "capabilities.dismissedMessage"

    private(set) var message: String?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func show(_ text: String?) {
        message = text == defaults.string(forKey: Self.dismissedKey) ? nil : text
    }

    func dismiss() {
        defaults.set(message, forKey: Self.dismissedKey)
        message = nil
    }
}

/// Menü panelinde mesaj satırı. Metin düz yazıdır (bağlantı ve biçim yorumlanmaz).
struct RemoteNoticeRow: View {
    let notice: RemoteNotice
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "megaphone")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("OK") { notice.dismiss() }
                .controlSize(.small)
                .accessibilityIdentifier("panel.remoteNotice.dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .accessibilityIdentifier("panel.remoteNotice")
    }
}
