// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Core
import Foundation
import Observation
import os
import Platform

/// Genel kısayol eylemleri (M7-T5, docs/ui_ux_brief.md §6.6).
enum ShortcutAction: String, CaseIterable, Codable, Identifiable {
    case stageMode, panicHide, nextStyle, toggleRim, syncBack, syncForward, nextScene
    var id: String { rawValue }

    var defaultShortcut: Hotkeys.Shortcut {
        let mods = UInt32(controlKey | optionKey | cmdKey)
        let key: Int = switch self {
        case .stageMode: kVK_ANSI_S
        case .panicHide: kVK_ANSI_H
        case .nextStyle: kVK_ANSI_L
        case .toggleRim: kVK_ANSI_I
        case .syncBack: kVK_LeftArrow
        case .syncForward: kVK_RightArrow
        case .nextScene: kVK_ANSI_N
        }
        return Hotkeys.Shortcut(keyCode: UInt32(key), modifiers: mods)
    }
}

extension Hotkeys.Shortcut {
    /// "⌃⌥⌘S" biçimi.
    var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]

    static func keyName(_ code: UInt32) -> String {
        if let index = functionKeys.firstIndex(of: Int(code)) { return "F\(index + 1)" }
        switch Int(code) {
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        default:
            return Self.character(for: code)?.uppercased() ?? "#\(code)"
        }
    }

    /// Geçerli klavye düzenine göre tuşun karakteri.
    static func character(for code: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }

    /// Kayıt sırasında: AppKit olayından (en az bir ⌃/⌥/⌘ gerekir).
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !flags.intersection([.control, .option, .command]).isEmpty else { return nil }
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: mods)
    }
}

/// Kısayolları kaydeder ve ayarlarını tutar (`shortcuts`, JSON: eylem → kısayol; kaldırılan eylem yok).
/// Kayıt başarısızsa (başka bir uygulama tutuyor) ya da iki eylem aynı kısayolu kullanıyorsa çakışma işaretlenir.
@MainActor
@Observable
final class ShortcutManager {
    static let key = "shortcuts"

    private(set) var shortcuts: [ShortcutAction: Hotkeys.Shortcut] = [:]
    /// Kaydedilemeyen ya da çakışan eylemler.
    private(set) var conflicts: Set<ShortcutAction> = []

    @ObservationIgnored private let hotkeys: Hotkeys
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ids: [ShortcutAction: UInt32] = [:]
    @ObservationIgnored private var handlers: [ShortcutAction: @MainActor () -> Void] = [:]
    @ObservationIgnored private let logger = Log.logger(.platform)

    init(hotkeys: Hotkeys, defaults: UserDefaults) {
        self.hotkeys = hotkeys
        self.defaults = defaults
        shortcuts = Self.load(defaults)
    }

    static func load(_ defaults: UserDefaults) -> [ShortcutAction: Hotkeys.Shortcut] {
        var result = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultShortcut) })
        if let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode([String: Hotkeys.Shortcut?].self, from: data) {
            for (raw, shortcut) in stored {
                guard let action = ShortcutAction(rawValue: raw) else { continue }
                result[action] = shortcut
            }
        }
        return result
    }

    private func save() {
        let stored = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0.rawValue, shortcuts[$0]) })
        defaults.set(try? JSONEncoder().encode(stored), forKey: Self.key)
    }

    func setHandler(_ action: ShortcutAction, _ handler: @escaping @MainActor () -> Void) { handlers[action] = handler }

    /// Kaydedici açıkken kısayollar durur: yoksa mevcut bir kısayola basmak kaydedilmek yerine eylemi çalıştırıyordu
    /// (M7-T5 elle test bulgusu). Kayıt bitince yeniden kaydedilir.
    private(set) var isSuspended = false

    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        for id in ids.values { hotkeys.unregister(id) }
        ids = [:]
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        registerAll()
    }

    /// Hepsini (yeniden) kaydeder.
    func registerAll() {
        guard !isSuspended else { return }
        for id in ids.values { hotkeys.unregister(id) }
        ids = [:]
        var conflicts = Set<ShortcutAction>()
        var used: [Hotkeys.Shortcut: ShortcutAction] = [:]
        for action in ShortcutAction.allCases {
            guard let shortcut = shortcuts[action] else { continue }
            if used[shortcut] != nil {
                conflicts.insert(action)
                continue
            }
            used[shortcut] = action
            do {
                ids[action] = try hotkeys.register(shortcut) { [weak self] in self?.handlers[action]?() }
            } catch {
                conflicts.insert(action)
                logger.error("Kısayol kaydedilemedi: \(action.rawValue, privacy: .public) \(shortcut.displayString, privacy: .public)")
            }
        }
        self.conflicts = conflicts
    }

    /// Kısayolu değiştirir (`nil` kaldırır); başka bir eylemde aynısı varsa çakışma olarak gösterilir.
    func set(_ action: ShortcutAction, _ shortcut: Hotkeys.Shortcut?) {
        shortcuts[action] = shortcut
        save()
        registerAll()
    }

    func restoreDefaults() {
        shortcuts = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultShortcut) })
        save()
        registerAll()
    }

    /// Testler: eylemi tetikle.
    func fire(_ action: ShortcutAction) { handlers[action]?() }
}
