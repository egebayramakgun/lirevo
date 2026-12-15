// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SceneEngine

/// App Intents'in uygulamadaki karşılıkları: menü ve kısayollarla aynı yollar.
extension AppEnvironment: IntentTarget {
    func intentScenes() async -> [LirevoScene] {
        await sceneStore?.all() ?? LirevoScene.builtins
    }

    func intentSelectScene(id: String) async -> Bool {
        guard let store = sceneStore, (try? await store.setActive(id: id)) != nil else { return false }
        menuScenes?.refresh()
        IntentRelaunch.afterIntent()
        return true
    }

    func intentStage(_ action: ToggleAction) {
        guard let stage else { return }
        if IntentRelaunch.launchedInBackground {
            // Arka plan sürecinde sahne çizilemez: yeni örnek açılınca açsın.
            if action != .off { UserDefaults.standard.set(true, forKey: IntentRelaunch.stageOnLaunchKey) }
            IntentRelaunch.afterIntent()
            return
        }
        switch action {
        case .on: stage.open()
        case .off: stage.close()
        case .toggle: stage.toggle()
        }
    }

    func intentLight(_ action: ToggleAction) {
        guard let menuScenes else { return }
        menuScenes.refresh()
        switch action {
        case .on: menuScenes.setRim(true)
        case .off: menuScenes.setRim(false)
        case .toggle: menuScenes.setRim(!menuScenes.rimOn)
        }
        IntentRelaunch.afterIntent()
    }

    func intentStyle(_ style: LirevoScene.Lyrics.Style?) {
        guard let menuScenes else { return }
        menuScenes.refresh()
        if let style { menuScenes.setStyle(style) } else { menuScenes.nextStyle() }
        IntentRelaunch.afterIntent()
    }

    func intentSync(by seconds: Double?) -> Double {
        let model = nowPlayingModel
        model.setUserOffset(seconds.map { model.userOffset + $0 } ?? 0)
        IntentRelaunch.afterIntent()
        return model.userOffset
    }
}
