// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Bir andaki söz durumu (docs/trd.md §4.5 `SceneFrame.lyrics`, §4.6 "Ortak görünüm modeli").
public struct LyricsFrame: Sendable, Equatable {
    public var time: TimeInterval
    /// Şu an söylenen satır (başlangıç ≤ t < bitiş); satırlar arası boşlukta ve ilk satırdan önce `nil`.
    public var lineIndex: Int?
    /// Aktif satırdaki son başlamış kelime. Satır başladı ama ilk kelime henüz başlamadıysa `nil`.
    public var wordIndex: Int?
    /// Aktif kelimenin ilerlemesi 0…1. Kelimeler arası boşlukta son başlamış kelime 1'de kalır.
    public var wordProgress: Double
    /// Aktif satırın ilerlemesi 0…1.
    public var lineProgress: Double
    /// Bitmiş en son satır (boşlukta ve aktif satırdan öncekiler için).
    public var previousLineIndex: Int?
    /// Henüz başlamamış ilk satır.
    public var nextLineIndex: Int?
    /// Sonraki satıra kalan süre; sonraki satır yoksa `nil`.
    public var timeToNextLine: TimeInterval?

    public static func empty(at time: TimeInterval) -> LyricsFrame {
        LyricsFrame(time: time, lineIndex: nil, wordIndex: nil, wordProgress: 0, lineProgress: 0,
                    previousLineIndex: nil, nextLineIndex: nil, timeToNextLine: nil)
    }

    /// Görünümün ortaya alacağı satır: aktif satır; boşlukta sonraki satır `leadIn` kadar yakınsa o, değilse önceki
    /// satır (yoksa sonraki).
    public func focusLineIndex(leadIn: TimeInterval = 0.6) -> Int? {
        if let lineIndex { return lineIndex }
        if let next = nextLineIndex, let wait = timeToNextLine, wait <= leadIn { return next }
        return previousLineIndex ?? nextLineIndex
    }
}

/// Zamana göre aktif satır/kelime/ilerleme (M5-T8). Kurulum O(n); sorgu ikili aramayla O(log n), ayırma yok
/// (kabul ölçütü ≤ 20 µs/sorgu). Zaman, `PlaybackClock`'un parça ofsetini içeren zamanıdır.
///
/// Örtüşen satırlar (düet, TTML): başlangıcı t'den önce olan en son satır bitmişse, örtüşen önceki birkaç satıra
/// bakılır; hâlâ süren varsa o aktiftir.
public struct LyricsTimeline: Sendable {
    public let document: LyricsDocument
    private let lineStarts: [Double]
    private let lineEnds: [Double]
    private let wordStarts: [[Double]]
    private let wordEnds: [[Double]]

    /// Örtüşme için geriye bakılan satır sayısı.
    static let overlapLookback = 4

    public init(document: LyricsDocument) {
        // Satırlar başlangıca göre sıralı olmalı (LyricsDocumentBuilder sıralı üretir); değilse sırala.
        var doc = document
        if !zip(doc.lines, doc.lines.dropFirst()).allSatisfy({ $0.start <= $1.start }) {
            doc.lines.sort { $0.start < $1.start }
        }
        self.document = doc
        lineStarts = doc.lines.map(\.start)
        lineEnds = doc.lines.map(\.end)
        wordStarts = doc.lines.map { $0.words.map(\.start) }
        wordEnds = doc.lines.map { $0.words.map(\.end) }
    }

    public var lines: [LyricLine] { document.lines }

    public func frame(at t: TimeInterval) -> LyricsFrame {
        var frame = LyricsFrame.empty(at: t)
        let count = lineStarts.count
        guard count > 0 else { return frame }
        // Başlangıcı ≤ t olan son satır.
        let last = Self.lastIndex(lineStarts, notAfter: t)
        let next = last + 1 < count ? last + 1 : nil
        frame.nextLineIndex = next
        frame.timeToNextLine = next.map { lineStarts[$0] - t }
        guard last >= 0 else { return frame }

        var active: Int?
        if t < lineEnds[last] {
            active = last
        } else {
            var i = last - 1
            while i >= 0, i >= last - Self.overlapLookback {
                if t < lineEnds[i] { active = i; break }
                i -= 1
            }
        }
        guard let line = active else {
            frame.previousLineIndex = last
            return frame
        }
        frame.lineIndex = line
        frame.previousLineIndex = line > 0 ? line - 1 : nil
        let span = lineEnds[line] - lineStarts[line]
        frame.lineProgress = span > 0 ? min(max((t - lineStarts[line]) / span, 0), 1) : 1

        let starts = wordStarts[line]
        let word = Self.lastIndex(starts, notAfter: t)
        if word >= 0 {
            frame.wordIndex = word
            let end = wordEnds[line][word], start = starts[word]
            frame.wordProgress = end > start ? min(max((t - start) / (end - start), 0), 1) : 1
        }
        return frame
    }

    /// `values` artan sırada; `values[i] <= t` olan en büyük i, yoksa -1.
    static func lastIndex(_ values: [Double], notAfter t: Double) -> Int {
        var low = 0, high = values.count
        while low < high {
            let mid = (low + high) >> 1
            if values[mid] <= t { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }
}
