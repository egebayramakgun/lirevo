// SPDX-License-Identifier: GPL-3.0-or-later

import NowPlaying
import Palette
import SwiftUI

/// Menü panelinin üst bölümü: kapak, başlık, sanatçı, kaynak rozeti, oynatma kontrolleri, palet önizlemesi ve
/// senkron kaydırıcısı (docs/ui_ux_brief.md §3, §4).
struct NowPlayingSection: View {
    let model: NowPlayingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let item = model.item {
                header(item)
                controls
                if let palette = model.palette { PaletteSwatches(palette: palette) }
                SyncSlider(model: model)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel.nowPlaying")
        .task { model.refreshOffset() }
    }

    private func header(_ item: NowPlayingModel.Item) -> some View {
        HStack(spacing: 10) {
            artwork
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .accessibilityIdentifier("panel.nowPlaying.title")
                Text(verbatim: item.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("panel.nowPlaying.artist")
                SourceBadge(model: model, source: item.source)
            }
            Spacer(minLength: 0)
        }
    }

    private var artwork: some View {
        Group {
            if let image = model.artwork {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
        .accessibilityIdentifier("panel.nowPlaying.artwork")
    }

    private var controls: some View {
        HStack(spacing: 18) {
            Spacer()
            control("backward.fill", Text("Previous track"), .previous, id: "previous")
            if model.state == .playing {
                control("pause.fill", Text("Pause"), .playPause, id: "playPause")
            } else {
                control("play.fill", Text("Play"), .playPause, id: "playPause")
            }
            control("forward.fill", Text("Next track"), .next, id: "next")
            Spacer()
        }
        .overlay(alignment: .trailing) {
            if model.commandFailed {
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(.yellow)
                    .help(Text("The command didn't reach the player."))
                    .accessibilityLabel(Text("The command didn't reach the player."))
            }
        }
    }

    private func control(_ symbol: String, _ label: Text, _ command: PlaybackCommand, id: String) -> some View {
        Button { model.send(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityIdentifier("panel.control.\(id)")
    }
}

/// Kaynak rozeti; tıklanınca "kaynağı sabitle" menüsü (docs/prd.md, `source.pinned`).
private struct SourceBadge: View {
    let model: NowPlayingModel
    let source: PlayerSource

    var body: some View {
        Menu {
            Picker(selection: Binding(get: { model.pinned }, set: { model.setPinned($0) })) {
                Text("Automatic").tag(PlayerSource?.none)
                Text(verbatim: "Spotify").tag(PlayerSource?.some(.spotify))
                Text("Music").tag(PlayerSource?.some(.music))
            } label: {
                Text("Source")
            }
            .pickerStyle(.inline)
        } label: {
            badge
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityIdentifier("panel.nowPlaying.source")
    }

    /// 10 pt rozet; sabitlenmişse iğne simgesi.
    private var badge: some View {
        HStack(spacing: 3) {
            if model.pinned != nil { Image(systemName: "pin.fill").font(.system(size: 8)) }
            Group {
                switch source {
                case .spotify: Text(verbatim: "Spotify")
                case .music: Text("Music")
                }
            }
            .font(.system(size: 10, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(.quaternary))
        .contentShape(Capsule())
    }
}

/// Paletin beş rolü (önizleme).
private struct PaletteSwatches: View {
    let palette: ResolvedPalette

    var body: some View {
        HStack(spacing: 6) {
            Text("Album colors")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            swatch(palette.lyric, Text("Lyrics"))
            swatch(palette.highlight, Text("Highlight"))
            swatch(palette.secondary, Text("Secondary text"))
            swatch(palette.rimPrimary, Text("Light 1"))
            swatch(palette.rimSecondary, Text("Light 2"))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel.palette")
    }

    private func swatch(_ color: OKLab, _ label: Text) -> some View {
        Circle()
            .fill(color.color)
            .overlay(Circle().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
            .frame(width: 14, height: 14)
            .help(label)
            .accessibilityLabel(label)
    }
}

/// Senkron kaydırıcısı: ±2 sn, ortada sıfır işareti, değer etiketi, çift tıklama ve Sıfırla düğmesi sıfırlar
/// (docs/ui_ux_brief.md §4, docs/app_flow.md §4).
private struct SyncSlider: View {
    let model: NowPlayingModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Sync")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            // Adım verilmez (41 işaret çizilirdi); değer modelde 0,1 sn'ye yuvarlanır.
            VStack(spacing: 1) {
                Slider(
                    value: Binding(get: { model.userOffset }, set: { model.setUserOffset($0) }),
                    in: -PlaybackClock.maxUserOffset...PlaybackClock.maxUserOffset)
                    .controlSize(.small)
                    .simultaneousGesture(TapGesture(count: 2).onEnded { model.setUserOffset(0) })
                    .accessibilityLabel(Text("Lyrics sync"))
                    .accessibilityValue(Text("\(NowPlayingModel.formattedOffset(model.userOffset)) s"))
                    .accessibilityIdentifier("panel.sync.slider")
                // Sıfır işareti: kaydırıcının ortasında, altında.
                Rectangle().fill(.secondary).frame(width: 1.5, height: 4).accessibilityHidden(true)
            }
            Text("\(NowPlayingModel.formattedOffset(model.userOffset)) s")
                .font(.system(size: 11).monospacedDigit())
                .frame(width: 48, alignment: .trailing)
                .accessibilityIdentifier("panel.sync.value")
            // Sıfırla (docs/app_flow.md §4): yalnız düzeltme varken; yer her zaman ayrılı, kaydırıcı kaymaz.
            Button { model.setUserOffset(0) } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help(Text("Reset sync"))
            .accessibilityLabel(Text("Reset sync"))
            .accessibilityIdentifier("panel.sync.reset")
            .opacity(model.userOffset == 0 ? 0 : 1)
            .disabled(model.userOffset == 0)
        }
    }
}
