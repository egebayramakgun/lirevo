// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// Cam kart (M7-T1, docs/ui_ux_brief.md §7.3): kapak, başlık, sanatçı, ilerleme, kontroller.
///
/// - macOS 26+: Liquid Glass (`glassEffect`), palet birincil rengiyle %12 renklendirme.
/// - macOS 14–15 (ya da `forceFallback`): `hudWindow` materyali + 0,5 pt %20 beyaz kenar.
/// - Kompakt 360×96, geniş 420×132, köşe 22 pt; kapak köşesi 12 pt.
public struct GlassCardView: View {
    public enum Size: String, Sendable, CaseIterable {
        case compact, wide
        public var dimensions: CGSize { self == .compact ? CGSize(width: 360, height: 96) : CGSize(width: 420, height: 132) }
    }

    public enum Command: Sendable, Equatable { case previous, playPause, next }

    public struct Content: Equatable {
        public var title: String
        public var artist: String
        public var artwork: NSImage?
        public var isPlaying: Bool

        public init(title: String, artist: String, artwork: NSImage? = nil, isPlaying: Bool) {
            self.title = title
            self.artist = artist
            self.artwork = artwork
            self.isPlaying = isPlaying
        }
    }

    let content: Content
    let size: Size
    /// Kontroller görünür mü (`card.controls`).
    let showsControls: Bool
    /// Kontroller tıklanabilir mi (kilit ekranında yalnız destekleyen host'ta).
    let interactive: Bool
    let highlight: Color
    let tint: Color
    let forceFallback: Bool
    /// İlerleme 0…1; çalarken saniyede iki kez okunur.
    let progress: @MainActor () -> Double
    let onCommand: @MainActor (Command) -> Void

    public init(content: Content, size: Size = .compact, showsControls: Bool = true, interactive: Bool = true,
                highlight: Color = Color(red: 1, green: 0.42, blue: 0.6), tint: Color = .clear, forceFallback: Bool = false,
                progress: @escaping @MainActor () -> Double = { 0 }, onCommand: @escaping @MainActor (Command) -> Void = { _ in }) {
        self.content = content
        self.size = size
        self.showsControls = showsControls
        self.interactive = interactive
        self.highlight = highlight
        self.tint = tint
        self.forceFallback = forceFallback
        self.progress = progress
        self.onCommand = onCommand
    }

    static let corner: CGFloat = 22
    /// Testler: `ImageRenderer` `NSVisualEffectView`'u çizemez; yerine düz koyu zemin.
    nonisolated(unsafe) static var drawsVisualEffect = true
    private var wide: Bool { size == .wide }

    public var body: some View {
        let dims = size.dimensions
        HStack(spacing: wide ? 16 : 12) {
            artwork
            VStack(alignment: .leading, spacing: wide ? 6 : 3) {
                Text(content.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(content.artist)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ProgressLine(progress: progress, color: highlight, animated: content.isPlaying)
                    .frame(height: 3)
                if showsControls && wide { controls.padding(.top, 2) }
            }
            if showsControls && !wide { controls }
        }
        .padding(wide ? 16 : 12)
        .frame(width: dims.width, height: dims.height)
        .background { background }
        .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("card")
    }

    private var artwork: some View {
        let side = size.dimensions.height - (wide ? 32 : 24)
        return Group {
            if let image = content.artwork {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.white.opacity(0.08))
                    Image(systemName: "music.note").font(.system(size: side * 0.35)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }

    private var controls: some View {
        HStack(spacing: wide ? 22 : 12) {
            button("backward.fill", .previous, label: Text("Previous"))
            button(content.isPlaying ? "pause.fill" : "play.fill", .playPause, label: content.isPlaying ? Text("Pause") : Text("Play"))
            button("forward.fill", .next, label: Text("Next"))
        }
        .font(.system(size: wide ? 18 : 15))
        .disabled(!interactive)
        .opacity(interactive ? 1 : 0.6)
    }

    private func button(_ symbol: String, _ command: Command, label: Text) -> some View {
        Button { onCommand(command) } label: {
            Image(systemName: symbol).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("card.\(command)")
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        if #available(macOS 26, *), !forceFallback {
            Color.clear.glassEffect(.regular.tint(tint.opacity(0.12)), in: shape)
        } else {
            ZStack {
                if Self.drawsVisualEffect { VisualEffectBackground() } else { Color(white: 0.12).opacity(0.85) }
                shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5)
            }
        }
    }
}

/// İnce ilerleme çizgisi; çalarken saniyede iki kez okunur (her karede değil).
struct ProgressLine: View {
    let progress: @MainActor () -> Double
    let color: Color
    let animated: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let value = min(max(progress(), 0), 1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.15))
                    Capsule().fill(color).frame(width: geo.size.width * value)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// macOS 14–15 kart zemini: `hudWindow`, pencere arkasını bulanıklaştırır.
struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
