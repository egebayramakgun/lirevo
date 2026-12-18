// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Carbon.HIToolbox
import Core
import Platform
import SceneEngine
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct ShortcutTests {
    func defaults() -> UserDefaults {
        let name = "ShortcutTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// Çalışan Lirevo varsayılan kısayolları tuttuğu için testler F13–F19 + ⌃⌥⌘⇧ kullanır.
    static func test(_ key: Int) -> Hotkeys.Shortcut {
        Hotkeys.Shortcut(keyCode: UInt32(key), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey))
    }

    @Test func defaultsAndDisplay() {
        let all = ShortcutManager.load(defaults())
        #expect(all.count == ShortcutAction.allCases.count)
        #expect(all[.stageMode]?.displayString == "⌃⌥⌘S" && all[.panicHide]?.displayString == "⌃⌥⌘H")
        #expect(all[.syncBack]?.displayString == "⌃⌥⌘←" && all[.syncForward]?.displayString == "⌃⌥⌘→")
        #expect(Set(ShortcutAction.allCases.map(\.defaultShortcut)).count == ShortcutAction.allCases.count)
    }

    /// Değiştirme kalıcı; aynı kısayol iki eylemde çakışma; kaldırma ve varsayılanlara dönüş.
    @Test func changeConflictClearRestore() {
        let d = defaults()
        let hotkeys = Hotkeys()
        defer { hotkeys.unregisterAll() }
        // Test sürecinde uygulamanın kendisi varsayılanları tutar: önce hepsini test tuşlarına al.
        let stored = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.enumerated().map { ($1.rawValue, Optional(Self.test(kVK_F13 + $0))) })
        d.set(try? JSONEncoder().encode(stored), forKey: ShortcutManager.key)
        let m = ShortcutManager(hotkeys: hotkeys, defaults: d)
        m.registerAll()
        #expect(m.conflicts.isEmpty && hotkeys.count == ShortcutAction.allCases.count)
        m.set(.nextScene, Self.test(kVK_F13))                           // stageMode ile aynı
        #expect(m.conflicts == [.nextScene])
        m.set(.nextScene, nil)
        #expect(m.conflicts.isEmpty && m.shortcuts[.nextScene] == nil)
        #expect(ShortcutManager.load(d)[.nextScene] == nil)          // kalıcı
        #expect(ShortcutManager.load(d)[.stageMode] == Self.test(kVK_F13))
        // Kayıt sırasında kısayollar durur, bitince geri gelir; durmuşken değişiklik kaydedilir, sonra çakışma görünür.
        m.set(.nextScene, Self.test(kVK_F19))
        m.suspend()
        #expect(hotkeys.count == 0 && m.isSuspended)
        m.set(.toggleRim, Self.test(kVK_F13))                            // stageMode ile aynı
        #expect(hotkeys.count == 0)
        m.resume()
        #expect(m.conflicts == [.toggleRim] && hotkeys.count == ShortcutAction.allCases.count - 1)
        m.restoreDefaults()
        #expect(ShortcutManager.load(d)[.nextScene] == ShortcutAction.nextScene.defaultShortcut)
    }

    @Test func handlersRun() {
        let d = defaults()
        let hotkeys = Hotkeys()
        defer { hotkeys.unregisterAll() }
        let m = ShortcutManager(hotkeys: hotkeys, defaults: d)
        var fired: [ShortcutAction] = []
        for action in ShortcutAction.allCases { m.setHandler(action) { fired.append(action) } }
        for action in ShortcutAction.allCases { m.fire(action) }
        #expect(fired == ShortcutAction.allCases)
    }

    /// Kayıt: en az bir ⌃/⌥/⌘ gerekir.
    @Test func recordingNeedsModifier() throws {
        func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                          characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: UInt16(kVK_ANSI_K)))
        }
        #expect(Hotkeys.Shortcut(event: try key([])) == nil)
        #expect(Hotkeys.Shortcut(event: try key([.shift])) == nil)
        let s = try #require(Hotkeys.Shortcut(event: try key([.command, .option])))
        #expect(s.modifiers == UInt32(cmdKey | optionKey) && s.keyCode == UInt32(kVK_ANSI_K))
    }

    /// Sonraki stil ve sonraki sahne döngüsü.
    @Test func cycles() async throws {
        let d = defaults()
        let store = SceneStore(folder: FileManager.default.temporaryDirectory.appending(path: "sc-\(UUID().uuidString)"), defaults: d, eventBus: EventBus())
        let state = MenuSceneState(store: store, defaults: d)
        state.setStyle(.constellation)
        state.nextStyle()
        #expect(state.style == .ship)                                     // sondan başa
        state.nextStyle()
        #expect(state.style == .fisheye)
        state.nextScene()
        for _ in 0..<100 where state.activeID == LirevoScene.defaultID { try await Task.sleep(for: .milliseconds(10)) }
        #expect(state.activeID == "builtin.club")
    }
}
