// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os

/// Parçanın sözleri hazır (docs/backend_schema.md §6 `lyricsReady`).
public struct LyricsReady: BusEvent, Equatable {
    public let document: LyricsDocument
    public init(document: LyricsDocument) { self.document = document }
}

/// Parça için gösterilecek söz yok (docs/backend_schema.md §6 `lyricsUnavailable`).
public struct LyricsUnavailable: BusEvent, Equatable {
    public enum Reason: String, Sendable {
        /// Hiçbir kaynakta yok.
        case notFound
        /// Yalnız senkronsuz söz var (söz katmanı gösterilmez, docs/app_flow.md §3).
        case unsyncedOnly
        /// Kaynaklar denenemedi (ağ yok, sınır); bağlantı gelince yeniden denenir.
        case unreachable
    }

    public let trackID: String
    public let reason: Reason
    /// `unsyncedOnly`: kullanıcı isterse gösterilecek yavaş kayan belge (`LyricsDocumentBuilder.buildUnsynced`).
    public let unsynced: LyricsDocument?
    public init(trackID: String, reason: Reason, unsynced: LyricsDocument? = nil) {
        self.trackID = trackID
        self.reason = reason
        self.unsynced = unsynced
    }
}

/// Son aramanın özeti: Sistem Durumu "Söz kaynağı" açıklaması (docs/app_flow.md §11).
public struct LyricsStatus: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case idle
        case searching
        case found(provider: ProviderID, quality: TimingQuality)
        case instrumental
        case unavailable(LyricsUnavailable.Reason)
    }

    public var trackID: String?
    public var kind: Kind

    public init(trackID: String?, kind: Kind) {
        self.trackID = trackID
        self.kind = kind
    }
}

/// Parça değişince sözleri bulur ve yayınlar (docs/app_flow.md §3, M5-T9).
///
/// - Yeni parça önceki aramayı iptal eder (hızlı atlamalarda istek birikmez).
/// - Sonuç `LyricsDocumentBuilder` ile belgeye çevrilir; zamanlı söz → `LyricsReady`, değilse `LyricsUnavailable`.
/// - Sağlık: son arama kaynaklara ulaşamadan bittiyse `degraded`, diğer durumlarda `ok` (sözün bulunamaması
///   arıza değildir).
public actor LyricsService: HealthReporting {
    public nonisolated let id = SubsystemID.lyrics

    private let chain: LyricsChain
    private let eventBus: EventBus
    private var task: Task<Void, Never>?
    private var currentTrackID: String?
    private var lastHealth: HealthState = .ok
    private let snapshot = OSAllocatedUnfairLock(initialState: LyricsStatus(trackID: nil, kind: .idle))
    private let logger = Log.logger(.lyrics)

    public init(chain: LyricsChain, eventBus: EventBus) {
        self.chain = chain
        self.eventBus = eventBus
    }

    public var health: HealthState { lastHealth }

    /// Eşzamanlı okuma (Sistem Durumu açıklaması).
    public nonisolated var status: LyricsStatus { snapshot.withLock { $0 } }

    /// Çalan parça değişti (`nil`: parça yok). Aynı parça yeniden gelirse arama tekrarlanmaz.
    public func update(_ query: TrackQuery?) {
        guard query?.trackID != currentTrackID else { return }
        task?.cancel()
        currentTrackID = query?.trackID
        guard let query else {
            setStatus(LyricsStatus(trackID: nil, kind: .idle))
            return
        }
        setStatus(LyricsStatus(trackID: query.trackID, kind: .searching))
        task = Task { [chain] in
            let resolution: LyricsResolution
            do {
                resolution = try await chain.resolve(query)
            } catch {
                return                                           // iptal: yeni parça devraldı
            }
            self.finish(query, resolution)
        }
    }

    /// Aynı parça için yeniden ara (ör. kullanıcı söz dosyası ekledi, bağlantı geldi).
    public func refresh(_ query: TrackQuery) {
        currentTrackID = nil
        update(query)
    }

    /// Testler: süren aramanın bitmesini bekler.
    public func waitForIdle() async {
        await task?.value
    }

    private func finish(_ query: TrackQuery, _ resolution: LyricsResolution) {
        guard query.trackID == currentTrackID, !Task.isCancelled else { return }
        let source = String(describing: resolution.source)
        if case let .found(result) = resolution.outcome,
           let document = LyricsDocumentBuilder.build(result, trackID: query.trackID, trackDuration: query.duration > 0 ? query.duration : nil) {
            logger.notice("Söz bulundu: \(result.provider.rawValue, privacy: .public), \(document.quality.rawValue, privacy: .public), \(document.lines.count, privacy: .public) satır, kaynak \(source, privacy: .public)")
            setStatus(LyricsStatus(trackID: query.trackID, kind: document.isInstrumental ? .instrumental
                : .found(provider: result.provider, quality: document.quality)))
            setHealth(.ok)
            eventBus.publish(LyricsReady(document: document))
            return
        }
        let reason: LyricsUnavailable.Reason
        switch resolution.outcome {
        case .unsyncedOnly: reason = .unsyncedOnly
        case .notFound where !resolution.failures.isEmpty: reason = .unreachable
        default: reason = .notFound
        }
        let failures = resolution.failures.map { "\($0.key.rawValue)=\($0.value)" }.sorted().joined(separator: ", ")
        logger.notice("Söz yok: \(reason.rawValue, privacy: .public), kaynak \(source, privacy: .public), hata [\(failures, privacy: .public)]")
        setStatus(LyricsStatus(trackID: query.trackID, kind: .unavailable(reason)))
        setHealth(reason == .unreachable ? .degraded(reason: "unreachable") : .ok)
        var unsynced: LyricsDocument?
        if case let .unsyncedOnly(result) = resolution.outcome {
            unsynced = LyricsDocumentBuilder.buildUnsynced(result, trackID: query.trackID, trackDuration: query.duration > 0 ? query.duration : nil)
        }
        eventBus.publish(LyricsUnavailable(trackID: query.trackID, reason: reason, unsynced: unsynced))
    }

    private func setStatus(_ status: LyricsStatus) {
        snapshot.withLock { $0 = status }
        // Sistem Durumu açıklamasını yenilesin diye sağlık değişmese de yayınlanır.
        eventBus.publish(HealthChanged(subsystem: id, state: lastHealth))
    }

    private func setHealth(_ state: HealthState) {
        guard state != lastHealth else { return }
        lastHealth = state
        eventBus.publish(HealthChanged(subsystem: id, state: state))
    }
}
