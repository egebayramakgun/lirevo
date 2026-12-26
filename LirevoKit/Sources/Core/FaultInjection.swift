// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

/// M8-T2: hata enjeksiyonu (docs/app_flow.md §13 matrisi). **Yalnız Debug derlemesinde** etkin; Release'de her sorgu
/// `false` döner.
///
/// Gerçek uygulamada: `open -n --env LIREVO_FAULTS=noMetal,noNetwork Lirevo.app` (virgülle; `all` hepsi). Testlerde
/// `FaultInjection.$override.withValue([...]) { ... }` (görev yerel).
public enum Fault: String, CaseIterable, Sendable {
    /// Metal cihazı yok: ışık ve Metal söz stilleri çizilemez.
    case noMetal
    /// Sistem sesi tap'i açılamıyor.
    case noAudioTap
    /// Ağ yok (söz, kapak ve palet istekleri).
    case noNetwork
    /// Kalıcı veritabanı açılamıyor.
    case badDatabase
    /// Spotify/Müzik otomasyon izni reddedilmiş.
    case noAutomation
    /// AppleScript her çağrıda zaman aşımına uğrar.
    case scriptTimeout
}

public enum FaultInjection {
    public static let environmentKey = "LIREVO_FAULTS"

    private static let state = OSAllocatedUnfairLock(initialState: parse(ProcessInfo.processInfo.environment[environmentKey]))

    static func parse(_ value: String?) -> Set<Fault> {
        guard let value, !value.isEmpty else { return [] }
        let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if names.contains("all") { return Set(Fault.allCases) }
        return Set(names.compactMap(Fault.init(rawValue:)))
    }

    /// Testler için görev yerel geçersiz kılma: paralel testler birbirinin hatalarını görmesin. İç içe görevler devralır.
    @TaskLocal public static var override: Set<Fault>?

    public static func isActive(_ fault: Fault) -> Bool {
        #if DEBUG
        if let override { return override.contains(fault) }
        return state.withLock { $0.contains(fault) }
        #else
        return false
        #endif
    }

    /// Etkin hatalar (teşhis).
    public static var active: Set<Fault> {
        #if DEBUG
        if let override { return override }
        return state.withLock { $0 }
        #else
        return []
        #endif
    }

    /// Testler için: etkin hataları değiştirir.
    public static func set(_ faults: Set<Fault>) {
        state.withLock { $0 = faults }
    }
}
