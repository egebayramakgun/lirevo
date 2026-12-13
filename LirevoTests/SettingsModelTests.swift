// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Core
import Platform
import Presentation
import SceneEngine
import SwiftUI
import Testing
@testable import Lirevo

@MainActor
@Suite(.serialized) struct SettingsModelTests {
    func make() -> (SettingsModel, SceneStore, UserDefaults, URL) {
        let name = "SettingsModelTests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let folder = FileManager.default.temporaryDirectory.appending(path: "settings-\(UUID().uuidString)")
        let store = SceneStore(folder: folder, defaults: d, eventBus: EventBus())
        return (SettingsModel(store: store, defaults: d), store, d, folder)
    }

    /// Hazır sahnede ilk değişiklik "(edited)" kopyası oluşturur ve etkinleştirir; sonrakiler aynı kopyaya gider.
    /// Canlı ayarlar hemen yazılır.
    @Test func editingBuiltinMakesOneCopy() async throws {
        let (model, store, d, folder) = make()
        defer { try? FileManager.default.removeItem(at: folder) }
        await model.reload()
        #expect(model.scene.id == "builtin.cinema")
        var changes = 0
        model.onChange = { changes += 1 }
        model.edit { $0.rim.thickness = 30 }
        #expect(!model.scene.builtin && model.scene.id.hasPrefix("user.") && model.scene.name.hasSuffix(")"))
        #expect(d.double(forKey: "rim.thickness") == 30 && changes == 1)        // canlı
        let copyID = model.scene.id
        model.edit { $0.rim.glow = 10 }
        await model.flush()
        #expect(model.scene.id == copyID)
        let active = await store.active()
        #expect(active.id == copyID && active.rim.thickness == 30 && active.rim.glow == 10)
        #expect(await store.all().count == 5)                                 // tek kopya
        #expect(await store.scene(id: "builtin.cinema") == LirevoScene.cinema) // hazır sahne değişmedi
        model.edit { $0.rim.glow = 10 }                                          // aynı değer: değişiklik yok
        #expect(changes == 2)
    }

    @Test func sceneManagement() async throws {
        let (model, store, _, folder) = make()
        defer { try? FileManager.default.removeItem(at: folder) }
        await model.reload()
        await model.duplicate(.club)
        #expect(model.scene.name == "Club" || model.scene.name.hasPrefix("Club"))
        #expect(!model.scene.builtin && model.scenes.count == 5)
        let copy = model.scene
        await model.rename(copy, to: "  Gece  ")
        #expect(await store.scene(id: copy.id)?.name == "Gece")
        await model.newScene()
        #expect(model.scenes.count == 6 && model.scene.lyrics.style == .visual)
        await model.delete(model.scene)
        #expect(model.scenes.count == 5 && model.scene.id == "builtin.cinema")  // etkin silinince Sinema

        let file = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString).lirevoscene")
        defer { try? FileManager.default.removeItem(at: file) }
        await model.export(copy, to: file)
        await model.importScene(from: file)
        #expect(model.scenes.count == 6 && model.lastError == nil)
        try Data(#"{"schema": 9, "id": "user.x"}"#.utf8).write(to: file)
        await model.importScene(from: file)
        #expect(model.lastError?.isEmpty == false)
    }

    @Test func advancedPreferences() {
        let (model, _, d, _) = make()
        model.visibilityMode = .stageOnly
        model.keepAwake = false
        model.stageIdleMinutes = 45
        model.setAutoHide(AutoHideRules.videoCallKey, false)
        model.addCustomAutoHide("com.example.a")
        model.addCustomAutoHide("com.example.a")
        #expect(d.string(forKey: VisibilityCoordinator.modeKey) == "stageOnly" && d.object(forKey: DisplayAwake.enabledKey) as? Bool == false)
        #expect(model.stageIdleMinutes == 30 && !model.autoHide(AutoHideRules.videoCallKey) && model.customAutoHideApps == ["com.example.a"])
        model.removeCustomAutoHide("com.example.a")
        #expect(model.customAutoHideApps.isEmpty)
    }

    /// Pencere her bölmede kurulabiliyor (çökme yok, boyut 720×520).
    @Test func windowBuilds() async {
        let (model, _, _, folder) = make()
        defer { try? FileManager.default.removeItem(at: folder) }
        await model.reload()
        let view = NSHostingView(rootView: SettingsView(model: model))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width >= 719 && view.fittingSize.height >= 519)
    }
}
