// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Kelime zamanının kaynağı (docs/backend_schema.md §5). `aligned` ayrılmıştır, v1'de üretilmez (docs/spikes/S4.md).
public enum TimingQuality: String, Codable, Sendable, Comparable {
    case exact, aligned, estimated

    /// Düşük kalite küçüktür: belge kalitesi satırların en düşüğüdür.
    private var rank: Int {
        switch self {
        case .estimated: 0
        case .aligned: 1
        case .exact: 2
        }
    }

    public static func < (lhs: TimingQuality, rhs: TimingQuality) -> Bool { lhs.rank < rhs.rank }
}

/// Söz sağlayıcı kimliği (`lyrics_document.provider`). Protokol genişletmeye açıktır (docs/trd.md §4.2).
public struct ProviderID: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let local = ProviderID(rawValue: "local")
    public static let lrclib = ProviderID(rawValue: "lrclib")
}

public struct LyricWord: Sendable, Equatable {
    public let text: String
    public let start: TimeInterval
    public let end: TimeInterval
    public var quality: TimingQuality

    public init(text: String, start: TimeInterval, end: TimeInterval, quality: TimingQuality) {
        self.text = text
        self.start = start
        self.end = end
        self.quality = quality
    }
}

public struct LyricLine: Sendable, Equatable {
    public let index: Int
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
    public var words: [LyricWord]
    public var translation: String?
    public var romanized: String?

    public init(index: Int, start: TimeInterval, end: TimeInterval, text: String, words: [LyricWord],
                translation: String? = nil, romanized: String? = nil) {
        self.index = index
        self.start = start
        self.end = end
        self.text = text
        self.words = words
        self.translation = translation
        self.romanized = romanized
    }
}

public struct LyricsDocument: Sendable, Equatable {
    public let trackID: String
    public let provider: ProviderID
    public let language: String?
    public let isInstrumental: Bool
    public var lines: [LyricLine]
    /// Belgenin en düşük kalitesi.
    public var quality: TimingQuality

    public init(trackID: String, provider: ProviderID, language: String?, isInstrumental: Bool, lines: [LyricLine],
                quality: TimingQuality) {
        self.trackID = trackID
        self.provider = provider
        self.language = language
        self.isInstrumental = isInstrumental
        self.lines = lines
        self.quality = quality
    }
}

/// Ham söz biçimi (`lyrics_document.raw_format`).
public enum LyricsFormat: String, Codable, Sendable, CaseIterable {
    case lrc, elrc, ttml, lyricsfile, plain
}

/// Ayrıştırıcının çıktısı: zamanlar kaynağın verdiği kadardır. Eksik bitişleri ve kelime zamanlarını sonraki adım
/// (`WordTimingEstimator`, M5-T6) tamamlar.
public struct ParsedLyrics: Sendable, Equatable {
    public var format: LyricsFormat
    /// Başlangıca göre sıralı satırlar. Boş metinli satırlar sessiz aralığı (önceki satırın bitişi) gösterir.
    public var lines: [ParsedLine]
    /// Kaynağın üst verileri (ör. `ti`, `ar`, `al`, `length`, `language`, `instrumental`). Anahtarlar küçük harf.
    public var metadata: [String: String]

    public init(format: LyricsFormat, lines: [ParsedLine], metadata: [String: String] = [:]) {
        self.format = format
        self.lines = lines
        self.metadata = metadata
    }

    /// Satır zamanları var mı (düz metinde yok).
    public var isSynced: Bool { format != .plain }

    /// En az bir satırda kaynak kelime zamanı var mı (`exact`).
    public var hasWordTiming: Bool { lines.contains { !$0.words.isEmpty } }
}

public struct ParsedLine: Sendable, Equatable {
    /// Saniye. Düz metinde 0.
    public var start: TimeInterval
    /// Kaynak verdiyse (TTML, lyricsfile); LRC'de yok.
    public var end: TimeInterval?
    /// Boşlukları sadeleştirilmiş satır metni.
    public var text: String
    /// Kaynak kelime zamanları; yoksa boş.
    public var words: [ParsedWord]

    public init(start: TimeInterval, end: TimeInterval? = nil, text: String, words: [ParsedWord] = []) {
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

public struct ParsedWord: Sendable, Equatable {
    /// Baş/son boşluksuz kelime (noktalama dahil).
    public var text: String
    public var start: TimeInterval
    /// Kaynak verdiyse ya da bir sonraki kelimeden çıkarılabildiyse.
    public var end: TimeInterval?

    public init(text: String, start: TimeInterval, end: TimeInterval? = nil) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// Ayrıştırma hatası. Sağlayıcı zinciri bu durumda bir sonraki kaynağa geçer (docs/trd.md §4.2).
public enum LyricsParseError: Error, Equatable, Sendable {
    /// Girdi boş ya da yalnız boşluk.
    case empty
    /// Biçim tanındı ama zamanlı satır yok.
    case noTimedLines
    /// Sözdizimi bozuk (ör. XML hatası, beklenen yapı yok).
    case malformed(String)
}

extension String {
    /// Boşlukları tek boşluğa indirir, baş/sondaki boşlukları atar.
    var collapsingWhitespace: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
