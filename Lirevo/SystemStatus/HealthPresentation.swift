// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Language
import SwiftUI

/// Alt sistemlerin kullanıcıya görünen adları (docs/app_flow.md §11).
/// Bilinmeyen kimlikler ham değerleriyle gösterilir.
extension SubsystemID {
    static let displayNames: [SubsystemID: LocalizedStringResource] = [
        .spotify: "Spotify connection",
        .music: "Music connection",
        .systemAudio: "System audio",
        .lyrics: "Lyrics source",
        .palette: "Album colors",
        .symbols: "Word icons",
        .rimLight: "Edge light",
        .lockScreen: "Lock screen layer",
        .power: "Power",
        .persistence: "Database",
        .updates: "Updates",
        .capabilities: "Remote configuration",
    ]

    var displayName: Text {
        if let resource = Self.displayNames[self] {
            Text(resource)
        } else {
            Text(verbatim: rawValue)
        }
    }
}

/// Durumların kullanıcı metni ve simgesi. `reason` teşhis amaçlıdır ve gösterilmez (docs/trd.md §7).
extension HealthState {
    var title: Text {
        switch self {
        case .ok: Text("Working")
        case .degraded: Text("Limited")
        case .unavailable: Text("Unavailable")
        case .disabled: Text("Off")
        }
    }

    var symbolName: String {
        switch self {
        case .ok: "checkmark.circle.fill"
        case .degraded: "exclamationmark.triangle.fill"
        case .unavailable: "xmark.octagon.fill"
        case .disabled: "minus.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .ok: .green
        case .degraded: .yellow
        case .unavailable: .red
        case .disabled: .secondary
        }
    }
}
