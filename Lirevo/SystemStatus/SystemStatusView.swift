// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import SwiftUI

/// Sistem Durumu penceresi (docs/app_flow.md §11): durum listesi ve satır eylemleri.
/// "Teşhis paketini kopyala" (M8-T7) ilgili görevle gelir.
struct SystemStatusView: View {
    let model: SystemStatusModel
    let showsSampleNotice: Bool
    var action: (HealthEntry) -> StatusRowAction? = { _ in nil }

    static let windowID = "systemStatus"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(model.entries) { entry in
                SystemStatusRow(entry: entry, action: action(entry))
            }
            .listStyle(.inset)
            .accessibilityIdentifier("status.list")

            Divider()
            HStack {
                if showsSampleNotice {
                    Label("Sample data (debug build)", systemImage: "testtube.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("status.sampleNotice")
                }
                Spacer()
                Button("Refresh") {
                    Task { await model.refresh() }
                }
                .accessibilityIdentifier("status.refresh")
            }
            .padding(10)
        }
        .frame(minWidth: 420, idealWidth: 460, minHeight: 320, idealHeight: 380)
        .task { await model.refresh() }
    }
}

/// Bir durum satırındaki kullanıcı eylemi.
struct StatusRowAction {
    enum Kind: String {
        /// Sistem izin istemini aç.
        case allow
        /// Sistem Ayarları'nda ilgili gizlilik bölümünü aç.
        case openSettings
    }

    let kind: Kind
    let perform: () -> Void

    var title: LocalizedStringResource {
        switch kind {
        case .allow: "Allow…"
        case .openSettings: "Open Settings"
        }
    }
}

private struct SystemStatusRow: View {
    let entry: HealthEntry
    let action: StatusRowAction?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.state.symbolName)
                .foregroundStyle(entry.state.tint)
                .font(.title3)
                .accessibilityHidden(true)
            entry.id.displayName
            Spacer()
            entry.state.title
                .foregroundStyle(.secondary)
            if let action {
                Button(action: action.perform) { Text(action.title) }
                    .controlSize(.small)
                    .accessibilityIdentifier("status.action.\(entry.id.rawValue).\(action.kind.rawValue)")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("status.row.\(entry.id.rawValue)")
    }
}
