// SPDX-License-Identifier: GPL-3.0-or-later

import Lyrics
import Observation
import SwiftUI

/// Masaüstü söz katmanının durumu (M5-T9). Ana iş parçacığında; değişiklikler görünümü yeniler.
@MainActor
@Observable
public final class LyricsPresentationModel {
    /// Gösterilen parçanın zaman çizelgesi; yoksa katman boş.
    public var timeline: LyricsTimeline?
    public var colors: LyricsColors = .fallback
    public var appearance = LyricsAppearance()
    public var style: LyricsStyle = .visual
    /// Kelime simgeleri (Visual ve Fisheye Visual) (eşleyici sözlerden sonra doldurur); başka parçanınsa çizilmez.
    public var icons: LyricsIconSet?
    /// Çalmıyorken zaman durur, görünüm kare üretmez.
    public var isPlaying = false
    /// Güç bütçesinin kare hızı (M4-T7).
    public var maxFramesPerSecond = 60
    /// Çalma konumu (parça ofseti dahil, `PlaybackClock.reading().lyricsPosition`). Her karede okunur.
    @ObservationIgnored public var position: @MainActor () -> TimeInterval = { 0 }

    public init() {}

    public var hasContent: Bool { timeline != nil }
}

/// Seçili stili çizer. Visual: `TimelineView` her ekran karesinde (güç bütçesi sınırında) çalma konumunu okur.
/// Fisheye, Ship ve kelime stilleri: Metal görünümü kendi ekran saatiyle çizer. Çalmıyorken zaman durur (son kare kalır).
public struct LyricsOverlayView: View {
    let model: LyricsPresentationModel
    /// Sahne Modu (M6-T7): aynı sözler, daha büyük yazı ve geniş satır.
    let appearanceOverride: LyricsAppearance?

    public init(model: LyricsPresentationModel, appearance: LyricsAppearance? = nil) {
        self.model = model
        appearanceOverride = appearance
    }

    private var appearance: LyricsAppearance {
        guard var override = appearanceOverride else { return model.appearance }
        override.reduceMotion = model.appearance.reduceMotion
        return override
    }

    public var body: some View {
        if let timeline = model.timeline {
            Group {
                switch model.style {
                case .visual:
                    TimelineView(.animation(minimumInterval: 1 / Double(max(model.maxFramesPerSecond, 1)), paused: !model.isPlaying)) { _ in
                        VisualLyricsView(lines: timeline.lines, frame: timeline.frame(at: model.position()),
                                         isInstrumental: timeline.document.isInstrumental,
                                         icons: model.icons?.trackID == timeline.document.trackID ? model.icons : nil,
                                         colors: model.colors,
                                         appearance: appearance)
                        .equatable()   // M8-T1: değişmeyen karede gövde yeniden hesaplanmaz
                    }
                case .fisheye, .ship, .focus, .collage, .constellation:
                    MetalLyricsView(style: model.style, timeline: timeline, icons: model.icons, colors: model.colors,
                                    appearance: appearance, isPlaying: model.isPlaying,
                                    maxFramesPerSecond: model.maxFramesPerSecond, position: model.position)
                }
            }
            .transition(.opacity)
            // Masaüstü katmanı erişilebilirlik ağacından gizli (docs/ui_ux_brief.md §10): tıklanamaz, sürekli değişen
            // metin VoiceOver'ı meşgul eder. Sözler Sahne Modu'nda da aynı görünümle çizilir.
            .accessibilityHidden(true)
        } else {
            Color.clear
        }
    }
}
