// SPDX-License-Identifier: GPL-3.0-or-later

import Carbon.HIToolbox
import Core

/// Genel kısayollar (docs/trd.md §4.8 `Hotkeys`): Carbon `RegisterEventHotKey`. Erişilebilirlik izni gerekmez.
/// M6-T6'da yalnız panik gizle; kısayol listesi, değiştirme ve çakışma uyarısı M7-T5'te.
@MainActor
public final class Hotkeys {
    public struct Shortcut: Sendable, Equatable, Hashable, Codable {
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
    private let logger = Log.logger(.platform)

    /// Olay işleyicisi süreç başına tektir (ikinci `InstallEventHandler` başarısız olur); kimlikler süreç genelinde
    /// benzersizdir ve kimlik → nesne tablosuyla yönlendirilir. Önceden her nesne kendi işleyicisini kuruyordu; test
    /// sürecinde iki nesne olunca ikincisi kaydedemiyordu (M7-T5).
    nonisolated(unsafe) private static var owners: [UInt32: Weak] = [:]
    nonisolated(unsafe) private static var nextID: UInt32 = 1
    nonisolated(unsafe) private static var handler: EventHandlerRef?

    private final class Weak { weak var value: Hotkeys?; init(_ v: Hotkeys) { value = v } }

    public init() {}

    /// Kaydeder; başka bir uygulama aynı kısayolu tutuyorsa `conflict`.
    @discardableResult
    public func register(_ shortcut: Shortcut, action: @escaping @MainActor () -> Void) throws -> UInt32 {
        try Self.installHandler()
        let id = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            logger.error("Kısayol kaydedilemedi: \(status, privacy: .public)")
            throw RegistrationError.conflict(status)
        }
        refs[id] = ref
        actions[id] = action
        Self.owners[id] = Weak(self)
        return id
    }

    public func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
        Self.owners[id] = nil
    }

    public func unregisterAll() {
        for id in Array(refs.keys) { unregister(id) }
    }

    /// Kayıtlı kısayol sayısı (testler).
    public var count: Int { refs.count }

    /// Testler ve olay işleyicisi: kimliğe bağlı eylemi çalıştırır.
    public func fire(id: UInt32) { actions[id]?() }

    private static let signature: OSType = 0x4C52_564F // "LRVO"

    private static func installHandler() throws {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKey = EventHotKeyID()
            let got = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard got == noErr, hotKey.signature == Hotkeys.signature else { return OSStatus(eventNotHandledErr) }
            let id = hotKey.id
            MainActor.assumeIsolated { Hotkeys.owners[id]?.value?.fire(id: id) }
            return noErr
        }, 1, &spec, nil, &handler)
        guard status == noErr else { throw RegistrationError.handler(status) }
    }
}
