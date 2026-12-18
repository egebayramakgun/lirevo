// SPDX-License-Identifier: GPL-3.0-or-later

import Palette
import SceneEngine
import SwiftUI

/// Menü panelinin sahne bölümü (M7-T2, docs/ui_ux_brief.md §3–4): sahne kartları, 2×2 hızlı geçişler, söz stili.
struct MenuSceneSection: View {
    let state: MenuSceneState
    let palette: ResolvedPalette?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(state.scenes) { scene in
                        SceneCard(scene: scene, selected: scene.id == state.activeID, palette: palette) { state.select(scene) }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 2)
            }
            // Kaydırma alanının ideal genişliği içeriğinkidir (4 kart ≈ 430 pt); sabitlenmezse panel genişler ve
            // içerik sola kayar (M7-T2 elle test bulgusu).
            .frame(width: MenuPanelView.width)
            .accessibilityIdentifier("panel.scenes")

            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    QuickToggle(symbol: "light.panel", title: Text("Light"), on: state.rimOn, id: "rim") { state.setRim(!state.rimOn) }
                    QuickToggle(symbol: "text.quote", title: Text("Lyrics"), on: state.lyricsOn, id: "lyrics") { state.setLyrics(!state.lyricsOn) }
                }
                GridRow {
                    QuickToggle(symbol: "rectangle.bottomhalf.filled", title: Text("Card"), on: state.cardOn, id: "card") { state.setCard(!state.cardOn) }
                    QuickToggle(symbol: "sparkles.tv", title: Text("Stage Mode"), on: false, id: "stage") { state.openStage() }
                }
            }
            .padding(.horizontal, 14)

            StylePicker(selection: state.style) { state.setStyle($0) }
                .disabled(!state.lyricsOn)
                .opacity(state.lyricsOn ? 1 : 0.5)
                .padding(.horizontal, 14)
        }
        .padding(.vertical, 12)
        .onAppear { state.refresh() }
    }
}

/// 96×64 sahne kartı: sahnenin ışık kalınlığı ve söz stilini gösteren küçük çizim, altında ad.
struct SceneCard: View {
    let scene: LirevoScene
    let selected: Bool
    let palette: ResolvedPalette?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ScenePreview(scene: scene, palette: palette)
                    .frame(width: 96, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(selected ? Self.accent(palette) : .primary.opacity(0.12), lineWidth: selected ? 2 : 0.5)
                    }
                name.font(.system(size: 11)).lineLimit(1).frame(width: 96)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("panel.scene.\(scene.id)")
    }

    /// Hazır sahne adları yerelleştirilir (kimlikten), kullanıcı sahneleri olduğu gibi.
    private var name: Text { scene.builtin ? Text(LocalizedStringKey(scene.name)) : Text(verbatim: scene.name) }

    static func accent(_ palette: ResolvedPalette?) -> Color {
        guard let c = palette?.rimPrimary.clampedToSRGB().sRGB else { return .accentColor }
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: 1)
    }
}

/// Sahnenin küçük çizimi: koyu zemin, kenarda kalınlığa göre ışık, ortada stilin satır düzeni.
struct ScenePreview: View {
    let scene: LirevoScene
    let palette: ResolvedPalette?

    var body: some View {
        let primary = SceneCard.accent(palette)
        let line = max(1, min(scene.rim.thickness / 6, 7))
        ZStack {
            LinearGradient(colors: [Color(white: 0.12), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
            if scene.rim.enabled {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(primary.opacity(0.35 + scene.rim.glow / 250), lineWidth: line)
                    .blur(radius: scene.rim.glow / 40)
            }
            if scene.lyrics.enabled { lines(primary) }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func lines(_ accent: Color) -> some View {
        switch scene.lyrics.style {
        case .visual:
            VStack(spacing: 4) { bar(40, accent); bar(28, .white.opacity(0.35)) }
        case .fisheye:
            VStack(spacing: 3) { bar(26, .white.opacity(0.3), 2); bar(46, accent, 4); bar(26, .white.opacity(0.3), 2) }
        case .ship:
            VStack(spacing: 3) { bar(30, .white.opacity(0.3), 2); bar(40, .white.opacity(0.5), 3); bar(52, accent, 4) }
                .rotation3DEffect(.degrees(30), axis: (x: 1, y: 0, z: 0))
        case .focus:
            VStack(spacing: 3) {
                bar(16, .white.opacity(0.2), 2).offset(x: -8)
                bar(22, .white.opacity(0.45), 3).offset(x: 6)
                bar(40, accent, 5)
            }
        case .collage:
            VStack(spacing: 4) {
                bar(20, .white.opacity(0.45), 3).offset(x: 6)
                RoundedRectangle(cornerRadius: 1).fill(accent.opacity(0.75)).frame(width: 38, height: 10)
                    .overlay(bar(26, .black.opacity(0.6), 3))
                    .rotationEffect(.degrees(-4))
            }
        case .constellation:
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 4, y: 14)); p.addLine(to: CGPoint(x: 18, y: 4)); p.addLine(to: CGPoint(x: 32, y: 14))
                }
                .stroke(.white.opacity(0.35), lineWidth: 1)
                Circle().fill(.white.opacity(0.5)).frame(width: 4).position(x: 4, y: 14)
                Circle().fill(.white.opacity(0.5)).frame(width: 4).position(x: 18, y: 4)
                Circle().fill(accent).frame(width: 6).position(x: 32, y: 14)
            }
            .frame(width: 36, height: 18)
        }
    }

    private func bar(_ width: CGFloat, _ color: Color, _ height: CGFloat = 4) -> some View {
        Capsule().fill(color).frame(width: width, height: height)
    }
}

/// Hızlı geçiş düğmesi: ikon + etiket, açıkken dolgulu.
struct QuickToggle: View {
    let symbol: String
    let title: Text
    let on: Bool
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 16)
                title.lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.07)))
            .foregroundStyle(on ? Color.white : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("panel.toggle.\(id)")
    }
}

/// Söz stili seçici: panel genişliğine sabit eşit düğmeler; dörde kadar tek sıra, fazlası 3 sütunlu ızgara (M7S).
/// Sistemin segmentli kontrolü uzun etiketle ("Fisheye Visual") panelden geniş yer isteyip menüyü kaydırıyordu
/// (M7-T2 elle test bulgusu).
struct StylePicker: View {
    let selection: LirevoScene.Lyrics.Style
    let onSelect: (LirevoScene.Lyrics.Style) -> Void

    static let options: [(LirevoScene.Lyrics.Style, LocalizedStringKey)] = [
        (.ship, "Ship"), (.fisheye, "Fisheye"), (.visual, "Visual"), (.focus, "Focus"), (.collage, "Collage"),
        (.constellation, "Constellation"),
    ]

    static var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 2), count: options.count <= 4 ? options.count : 3)
    }

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 2) {
            ForEach(Self.options, id: \.0) { style, title in
                Button { onSelect(style) } label: {
                    Text(title)
                        .font(.system(size: 11, weight: style == selection ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(style == selection ? Color.accentColor : .clear))
                        .foregroundStyle(style == selection ? Color.white : Color.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(style == selection ? .isSelected : [])
                .accessibilityIdentifier("panel.lyricsStyle.\(style.rawValue)")
            }
        }
        .padding(2)
        .frame(width: MenuPanelView.width - 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Lyrics style"))
        .accessibilityIdentifier("panel.lyricsStyle")
    }
}
