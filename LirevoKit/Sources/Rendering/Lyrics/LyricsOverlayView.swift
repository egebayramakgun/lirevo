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
    /// Çalmıyorken zaman durur, görünüm kare üretmez.
    public var isPlaying = false
    /// Güç bütçesinin kare hızı (M4-T7).
    public var maxFramesPerSecond = 60
    /// Çalma konumu (parça ofseti dahil, `PlaybackClock.reading().lyricsPosition`). Her karede okunur.
    @ObservationIgnored public var position: @MainActor () -> TimeInterval = { 0 }

    public init() {}

    public var hasContent: Bool { timeline != nil }
}

/// `TimelineView` ile her ekran karesinde (güç bütçesi sınırında) çalma konumunu okuyup Visual stili çizer.
/// Çalmıyorken zaman çizelgesi durur (son kare kalır).
public struct LyricsOverlayView: View {
    let model: LyricsPresentationModel

    public init(model: LyricsPresentationModel) { self.model = model }

    public var body: some View {
        if let timeline = model.timeline {
            TimelineView(.animation(minimumInterval: 1 / Double(max(model.maxFramesPerSecond, 1)), paused: !model.isPlaying)) { _ in
                let frame = timeline.frame(at: model.position())
                VisualLyricsView(lines: timeline.lines, frame: frame, isInstrumental: timeline.document.isInstrumental,
                                 colors: model.colors, appearance: model.appearance)
            }
            .transition(.opacity)
        } else {
            Color.clear
        }
    }
}
