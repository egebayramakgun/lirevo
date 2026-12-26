// SPDX-License-Identifier: GPL-3.0-or-later

/// Uzaktan kapatılabilen söz kaynağı (M8-T3). Kapalıyken istek yapılmaz ve **hata** döner: "yok" dönseydi şarkı
/// önbelleğe "sözü yok" diye yazılır, kaynak geri açılınca da günlerce sözsüz kalırdı.
public struct GatedLyricsProvider: LyricsProvider {
    private let base: any LyricsProvider
    private let isEnabled: @Sendable () -> Bool

    public init(_ base: any LyricsProvider, isEnabled: @escaping @Sendable () -> Bool) {
        self.base = base
        self.isEnabled = isEnabled
    }

    public var id: ProviderID { base.id }
    public var priority: Int { base.priority }
    public var skipsCache: Bool { base.skipsCache }

    public func fetch(_ query: TrackQuery) async throws -> LyricsResult? {
        guard isEnabled() else { throw LyricsProviderError.server(503) }
        return try await base.fetch(query)
    }
}
