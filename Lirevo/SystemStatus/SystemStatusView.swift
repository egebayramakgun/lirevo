// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import SwiftUI

/// Sistem Durumu penceresi (docs/app_flow.md §11). İskelet: durum listesi.
/// Satır eylemleri ("İzni aç" vb.) ve "Teşhis paketini kopyala" (M8-T7) ilgili servislerle gelir.
struct SystemStatusView: View {
    let model: SystemStatusModel
    let showsSampleNotice: Bool

    static let windowID = "systemStatus"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(model.entries) { entry in
                SystemStatusRow(entry: entry)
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

private struct SystemStatusRow: View {
    let entry: HealthEntry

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
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("status.row.\(entry.id.rawValue)")
    }
}
