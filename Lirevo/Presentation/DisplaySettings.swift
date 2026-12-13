// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CoreGraphics
import Foundation

/// Ekran başına ayarlar (M7-T3 Ekranlar sekmesi, docs/ui_ux_brief.md §6.5, backend_schema §3 `screens.config`).
/// Ekranlar `CGDirectDisplayID` yerine kalıcı UUID ile tanınır (kimlik yeniden başlatmada değişebilir).
struct DisplaySettings: Codable, Equatable {
    static let key = "screens.config"
    static let lyricsScreenKey = "lyrics.screen"

    struct Screen: Codable, Equatable {
        var rim = true
    }

    var screens: [String: Screen] = [:]

    init() {}

    init(defaults: UserDefaults) {
        self = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(DisplaySettings.self, from: $0) } ?? DisplaySettings()
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    func rimEnabled(uuid: String?) -> Bool { uuid.flatMap { screens[$0]?.rim } ?? true }

    static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let cf = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, cf) as String?
    }

    /// Şu an bağlı ekranlar: (kimlik, UUID, ad, ana ekran mı).
    @MainActor
    static func connected() -> [(id: CGDirectDisplayID, uuid: String, name: String, isMain: Bool)] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value)
            guard let uuid = uuid(of: id) else { return nil }
            return (id, uuid, screen.localizedName, screen.frame.origin == .zero)
        }
    }

    static func isConnected(_ uuid: String) -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return false }
        return ids.contains { Self.uuid(of: $0) == uuid }
    }
}
