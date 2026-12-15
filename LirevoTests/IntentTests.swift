// SPDX-License-Identifier: GPL-3.0-or-later

import AppIntents
import SceneEngine
import Testing
@testable import Lirevo

@MainActor
final class FakeIntentTarget: IntentTarget {
    var log: [String] = []
    var offset = 0.0
    func intentScenes() async -> [LirevoScene] { LirevoScene.builtins }
    func intentSelectScene(id: String) async -> Bool { log.append("scene \(id)"); return LirevoScene.builtins.contains { $0.id == id } }
    func intentStage(_ action: ToggleAction) { log.append("stage \(action.rawValue)") }
    func intentLight(_ action: ToggleAction) { log.append("light \(action.rawValue)") }
    func intentStyle(_ style: LirevoScene.Lyrics.Style?) { log.append("style \(style?.rawValue ?? "next")") }
    func intentSync(by seconds: Double?) -> Double {
        offset = seconds.map { offset + $0 } ?? 0
        log.append("sync \(offset)")
        return offset
    }
}

/// M7-T6: Kestirmeler eylemleri uygulamaya ulaşır; sahne listesi ve seçimi, Sahne Modu, ışık, stil, senkron.
@MainActor
@Suite(.serialized) struct IntentTests {
    @Test func intentsReachTheApp() async throws {
        let fake = FakeIntentTarget()
        IntentBridge.target = fake
        defer { IntentBridge.target = nil }

        let scenes = try await SceneQuery().suggestedEntities()
        #expect(scenes.map(\.id) == LirevoScene.builtins.map(\.id))
        #expect(try await SceneQuery().entities(for: ["builtin.club"]).map(\.id) == ["builtin.club"])

        let select = SelectSceneIntent()
        select.scene = SceneEntity(.club)
        _ = try await select.perform()

        let stage = StageModeIntent()
        stage.action = .toggle
        _ = try await stage.perform()
        let light = EdgeLightIntent()
        light.action = .off
        _ = try await light.perform()
        let style = LyricsStyleIntent()
        style.style = .ship
        _ = try await style.perform()
        style.style = .next
        _ = try await style.perform()
        let sync = LyricsSyncIntent()
        sync.milliseconds = 300
        sync.reset = false
        _ = try await sync.perform()
        sync.reset = true
        _ = try await sync.perform()

        #expect(fake.log == ["scene builtin.club", "stage toggle", "light off", "style ship", "style next", "sync 0.3", "sync 0.0"])
    }

    @Test func missingSceneAndNotReady() async throws {
        let fake = FakeIntentTarget()
        IntentBridge.target = fake
        let select = SelectSceneIntent()
        select.scene = SceneEntity(LirevoScene(id: "user.gone", name: "Gone"))
        await #expect(throws: IntentError.self) { _ = try await select.perform() }
        IntentBridge.target = nil
        await #expect(throws: IntentError.self) { _ = try await IntentBridge.waitForTarget() }
    }

    @Test func styleChoices() {
        #expect(LyricsStyleChoice.ship.style == .ship && LyricsStyleChoice.next.style == nil)
        #expect(Set(LyricsStyleChoice.allCases.compactMap(\.style)) == Set(LirevoScene.Lyrics.Style.allCases))
        #expect(LirevoShortcuts.appShortcuts.count == 4)
    }
}
