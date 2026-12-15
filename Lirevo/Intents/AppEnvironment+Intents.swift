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
        return true
    }

    func intentStage(_ action: ToggleAction) {
        guard let stage else { return }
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
    }

    func intentStyle(_ style: LirevoScene.Lyrics.Style?) {
        guard let menuScenes else { return }
        menuScenes.refresh()
        if let style { menuScenes.setStyle(style) } else { menuScenes.nextStyle() }
    }

    func intentSync(by seconds: Double?) -> Double {
        let model = nowPlayingModel
        model.setUserOffset(seconds.map { model.userOffset + $0 } ?? 0)
        return model.userOffset
    }
}
