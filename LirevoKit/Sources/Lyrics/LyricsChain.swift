// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Persistence

/// Zincirin sonucu.
public enum LyricsOutcome: Sendable, Equatable {
    /// Zamanlı söz ya da enstrümantal parça.
    case found(LyricsResult)
    /// Yalnız senkronsuz söz var (docs/app_flow.md §3: söz katmanı gösterilmez, kartta ikon).
    case unsyncedOnly(LyricsResult)
    case notFound

    public var result: LyricsResult? {
        switch self {
        case let .found(r), let .unsyncedOnly(r): r
        case .notFound: nil
        }
    }
}

/// Zincir adımlarının teşhis kaydı (log ve testler).
public struct LyricsResolution: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case cache
        /// Süresi dolmuş önbellek kaydı: sağlayıcılar hata verdiği için kullanıldı (ağ yok).
        case staleCache
        case provider(ProviderID)
        case none
    }

    public var outcome: LyricsOutcome
    public var source: Source
    /// Hata veren sağlayıcılar.
    public var failures: [ProviderID: LyricsProviderError]
    /// Önbelleğe yazıldı mı.
    public var cached: Bool
}

/// Önbellek → sağlayıcılar (öncelik sırasıyla) → sonuç (docs/trd.md §4.2, docs/app_flow.md §5).
///
/// - İlk **zamanlı** sonuç kazanır. Senkronsuz sonuç akılda tutulur, sonraki sağlayıcılar zamanlı söz için denenir.
/// - Sağlayıcının ham sözü ayrıştırılamazsa (`LyricsParseError`) o sağlayıcı "yok" sayılır, zincir sürer.
/// - Hata veren sağlayıcı varsa ve sonuç bulunamadıysa negatif önbelleğe yazılmaz; süresi dolmuş olumlu kayıt varsa
///   o kullanılır (senkronsuz kayıt da).
/// - İptal (`CancellationError`) yayılır, önbelleğe yazılmaz.
public struct LyricsChain: Sendable {
    public let providers: [any LyricsProvider]
    public let cache: CacheProvider?
    private let now: @Sendable () -> Date

    public init(providers: [any LyricsProvider], cache: CacheProvider?, now: @escaping @Sendable () -> Date = Date.init) {
        self.providers = providers.sorted { $0.priority < $1.priority }
        self.cache = cache
        self.now = now
    }

    public func resolve(_ query: TrackQuery) async throws -> LyricsResolution {
        var failures: [ProviderID: LyricsProviderError] = [:]
        var unsynced: LyricsResult?
        // Önbelleği atlayan sağlayıcılar (yerel dosya) önce: sonuçları önbelleğe yazılmaz.
        for provider in providers where provider.skipsCache {
            switch try await attempt(provider, query) {
            case let .usable(result):
                return LyricsResolution(outcome: .found(result), source: .provider(provider.id), failures: [:], cached: false)
            case let .unsynced(result):
                if unsynced == nil { unsynced = result }
            case let .failed(error):
                failures[provider.id] = error
            case .none:
                break
            }
        }

        var stale: LyricsOutcome?
        if let cache {
            switch await cache.lookup(query, now: now()) {
            case let .hit(outcome):
                // Önbellekte yalnız senkronsuz ya da "yok" var, ama yerel senkronsuz dosya varsa o tercih edilir.
                if let unsynced, outcome == .notFound {
                    return LyricsResolution(outcome: .unsyncedOnly(unsynced), source: .provider(unsynced.provider), failures: failures, cached: false)
                }
                return LyricsResolution(outcome: outcome, source: .cache, failures: failures, cached: false)
            case let .expired(outcome):
                stale = outcome
            case .miss:
                break
            }
        }

        var remoteUnsynced: LyricsResult?
        for provider in providers where !provider.skipsCache {
            switch try await attempt(provider, query) {
            case let .usable(result):
                try Task.checkCancellation()
                let cached = await cache?.store(.found(result), for: query, now: now()) ?? false
                return LyricsResolution(outcome: .found(result), source: .provider(provider.id), failures: failures, cached: cached)
            case let .unsynced(result):
                if remoteUnsynced == nil { remoteUnsynced = result }
            case let .failed(error):
                failures[provider.id] = error
            case .none:
                break
            }
        }
        try Task.checkCancellation()
        let localUnsynced = unsynced
        unsynced = localUnsynced ?? remoteUnsynced

        if !failures.isEmpty, unsynced == nil, let stale, stale != .notFound {
            return LyricsResolution(outcome: stale, source: .staleCache, failures: failures, cached: false)
        }
        let outcome: LyricsOutcome = unsynced.map { .unsyncedOnly($0) } ?? .notFound
        // Hata varsa "bulunamadı"/"senkronsuz" kesin değil: yazma, bağlantı gelince yeniden dene. Önbelleğe yalnız
        // uzak kaynakların sonucu yazılır (yerel senkronsuz dosya önbelleğe girmez).
        let remoteOutcome: LyricsOutcome = remoteUnsynced.map { .unsyncedOnly($0) } ?? .notFound
        let cached = failures.isEmpty ? await cache?.store(remoteOutcome, for: query, now: now()) ?? false : false
        let source: LyricsResolution.Source = unsynced.map { .provider($0.provider) } ?? .none
        return LyricsResolution(outcome: outcome, source: source, failures: failures, cached: cached)
    }
}

extension LyricsChain {
    enum Attempt {
        case usable(LyricsResult)
        case unsynced(LyricsResult)
        case failed(LyricsProviderError)
        case none
    }

    /// Tek sağlayıcı: ayrıştırma hatası "yok", iptal yayılır, diğer hatalar sınıflanır.
    func attempt(_ provider: any LyricsProvider, _ query: TrackQuery) async throws -> Attempt {
        try Task.checkCancellation()
        do {
            guard let result = try await provider.fetch(query) else { return .none }
            return result.isUsable ? .usable(result) : .unsynced(result)
        } catch is CancellationError {
            throw CancellationError()
        } catch is LyricsParseError {
            return .none
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return .failed(LyricsProviderError.from(error))
        }
    }
}

/// SQLite önbelleği (`lyrics_document`): olumlu sonuç 90 gün, olumsuz ve senkronsuz 3 gün (docs/trd.md §4.2).
/// Kayıt, sözün süresi sorgudan ±2 sn'den fazla farklıysa isabet sayılmaz (aynı adlı farklı sürüm).
public struct CacheProvider: Sendable {
    public static let foundTTL: TimeInterval = 90 * 24 * 60 * 60
    public static let negativeTTL: TimeInterval = 3 * 24 * 60 * 60
    public static let durationTolerance: TimeInterval = 2

    public enum Lookup: Sendable, Equatable {
        case hit(LyricsOutcome)
        case expired(LyricsOutcome)
        case miss
    }

    private let database: AppDatabase
    private let logger = Log.logger(.lyrics)

    public init(database: AppDatabase) { self.database = database }

    public func lookup(_ query: TrackQuery, now: Date) async -> Lookup {
        guard let record = try? await database.cachedLyrics(trackID: query.trackID) else { return .miss }
        if let ms = record.durationMs, query.duration > 0,
           abs(Double(ms) / 1000 - query.duration) > Self.durationTolerance {
            return .miss
        }
        guard let outcome = Self.outcome(from: record) else { return .miss }
        return record.expiresAt > now ? .hit(outcome) : .expired(outcome)
    }

    /// Yazar; başarılıysa `true`. Yazma hatası zinciri bozmaz (önbellek yalnız hızlandırır).
    @discardableResult
    public func store(_ outcome: LyricsOutcome, for query: TrackQuery, now: Date) async -> Bool {
        let record: LyricsCacheRecord
        switch outcome {
        case let .found(r):
            record = Self.record(r, status: .found, query: query, now: now, ttl: Self.foundTTL)
        case let .unsyncedOnly(r):
            record = Self.record(r, status: .unsyncedOnly, query: query, now: now, ttl: Self.negativeTTL)
        case .notFound:
            record = LyricsCacheRecord(trackID: query.trackID, status: .notFound,
                                       durationMs: query.duration > 0 ? Int((query.duration * 1000).rounded()) : nil,
                                       fetchedAt: now, expiresAt: now.addingTimeInterval(Self.negativeTTL))
        }
        let track = TrackRecord(id: query.trackID, source: query.source, sourceTrackID: nil, title: query.title,
                                artist: query.artist, album: query.album, durationMs: Int((query.duration * 1000).rounded()))
        do {
            try await database.storeLyrics(record, track: track, now: now)
            return true
        } catch {
            logger.error("Söz önbelleğine yazılamadı: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    private static func record(_ r: LyricsResult, status: LyricsCacheRecord.Status, query: TrackQuery, now: Date,
                               ttl: TimeInterval) -> LyricsCacheRecord {
        let duration = r.duration ?? (query.duration > 0 ? query.duration : nil)
        return LyricsCacheRecord(
            trackID: query.trackID, status: status, provider: r.provider.rawValue, providerRef: r.providerRef,
            language: r.language, timingQuality: r.parsed.hasWordTiming ? TimingQuality.exact.rawValue : TimingQuality.estimated.rawValue,
            isInstrumental: r.isInstrumental, rawFormat: r.parsed.format.rawValue, rawPayload: r.raw,
            durationMs: duration.map { Int(($0 * 1000).rounded()) }, fetchedAt: now, expiresAt: now.addingTimeInterval(ttl))
    }

    /// Kayıttan sonuç; ham söz ayrıştırılamazsa `nil` (isabet sayılmaz).
    static func outcome(from record: LyricsCacheRecord) -> LyricsOutcome? {
        switch record.status {
        case .notFound:
            return .notFound
        case .found, .unsyncedOnly:
            let format = record.rawFormat.flatMap(LyricsFormat.init(rawValue:))
            let parsed: ParsedLyrics
            if record.isInstrumental, (record.rawPayload ?? "").allSatisfy(\.isWhitespace) {
                parsed = ParsedLyrics(format: format ?? .plain, lines: [])
            } else {
                guard let raw = record.rawPayload, let p = try? LyricsParser.parse(raw, format: format) else { return nil }
                parsed = p
            }
            let result = LyricsResult(
                provider: ProviderID(rawValue: record.provider ?? "unknown"), providerRef: record.providerRef,
                raw: record.rawPayload ?? "", parsed: parsed, language: record.language, isInstrumental: record.isInstrumental,
                duration: record.durationMs.map { Double($0) / 1000 })
            return record.status == .found ? .found(result) : .unsyncedOnly(result)
        }
    }
}
