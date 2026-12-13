// SPDX-License-Identifier: GPL-3.0-or-later

import Carbon.HIToolbox
import Core

/// Genel kısayollar (docs/trd.md §4.8 `Hotkeys`): Carbon `RegisterEventHotKey`. Erişilebilirlik izni gerekmez.
/// M6-T6'da yalnız panik gizle; kısayol listesi, değiştirme ve çakışma uyarısı M7-T5'te.
@MainActor
public final class Hotkeys {
    public struct Shortcut: Sendable, Equatable {
        public let keyCode: UInt32
        public let modifiers: UInt32
        public init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }

        /// ⌃⌥⌘H (docs/ui_ux_brief.md §6.6).
        public static let panicHide = Shortcut(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | optionKey | cmdKey))
        /// ⌃⌥⌘S: Sahne Modu (M6-T7).
        public static let stageMode = Shortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey | cmdKey))
    }

    public enum RegistrationError: Error, Equatable { case conflict(OSStatus), handler(OSStatus) }

    private var actions: [UInt32: @MainActor () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1
    private var handler: EventHandlerRef?
    private let logger = Log.logger(.platform)

    /// Olay işleyicisi tek: C geri çağrısı buraya yönlendirir.
    nonisolated(unsafe) private static weak var shared: Hotkeys?

    public init() {}

    /// Kaydeder; başka bir uygulama aynı kısayolu tutuyorsa `conflict`.
    @discardableResult
    public func register(_ shortcut: Shortcut, action: @escaping @MainActor () -> Void) throws -> UInt32 {
        try installHandler()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            logger.error("Kısayol kaydedilemedi: \(status, privacy: .public)")
            throw RegistrationError.conflict(status)
        }
        refs[id] = ref
        actions[id] = action
        return id
    }

    public func unregisterAll() {
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs = [:]
        actions = [:]
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        if Self.shared === self { Self.shared = nil }
    }

    /// Kayıtlı kısayol sayısı (testler).
    public var count: Int { refs.count }

    /// Testler ve olay işleyicisi: kimliğe bağlı eylemi çalıştırır.
    public func fire(id: UInt32) { actions[id]?() }

    private static let signature: OSType = 0x4C52_564F // "LRVO"

    private func installHandler() throws {
        guard handler == nil else { return }
        Self.shared = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKey = EventHotKeyID()
            let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard got == noErr, hotKey.signature == Hotkeys.signature else { return OSStatus(eventNotHandledErr) }
            let id = hotKey.id
            MainActor.assumeIsolated { Hotkeys.shared?.fire(id: id) }
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else { throw RegistrationError.handler(status) }
    }
}
