// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import NowPlaying
import Observation
import Presentation
import SceneEngine

/// İlk açılış (M7-T4, docs/app_flow.md §2, docs/ui_ux_brief.md §5): 4 adım. İzin adımları atlanabilir; atlanan ya da
/// reddedilen izin uygulamayı bozmaz, yalnız ilgili özellik düşük modda çalışır.
@MainActor
@Observable
final class OnboardingModel {
    static let completedKey = "onboarding.completed"

    enum Step: Int, CaseIterable { case welcome, automation, audio, scene }

    /// Bir oynatıcının izin adımındaki durumu.
    enum PlayerState: Equatable {
        case idle, asking, granted, denied, notRunning, skipped
    }

    enum AudioState: Equatable { case idle, requested, skipped }

    private(set) var step = Step.welcome
    private(set) var players: [PlayerSource: PlayerState] = [.spotify: .idle, .music: .idle]
    private(set) var audio = AudioState.idle
    private(set) var sceneID = LirevoScene.defaultID
    /// Kartın üzerine gelince demo o sahneyi gösterir.
    var hoveredSceneID: String?
    private(set) var visibility = VisibilityMode.always

    /// Demo sahnesi: üzerine gelinen ya da seçili sahne.
    var demoScene: LirevoScene {
        let id = hoveredSceneID ?? sceneID
        return LirevoScene.builtins.first { $0.id == id } ?? .cinema
    }

    struct Actions {
        var requestAutomation: @MainActor (PlayerSource) async -> AutomationStatus = { _ in .unknown(0) }
        var openAutomationSettings: @MainActor () -> Void = {}
        var requestAudio: @MainActor () -> Void = {}
        var selectScene: @MainActor (String) -> Void = { _ in }
        var setVisibility: @MainActor (VisibilityMode) -> Void = { _ in }
        var finished: @MainActor () -> Void = {}
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let actions: Actions

    init(defaults: UserDefaults, actions: Actions) {
        self.defaults = defaults
        self.actions = actions
    }

    static func needsOnboarding(_ defaults: UserDefaults) -> Bool { !defaults.bool(forKey: completedKey) }

    var isLastStep: Bool { step == .scene }

    func next() {
        // Atlanan izinler "atlandı" olarak işaretlenir (uyarı metni görünür).
        if step == .automation {
            for (player, state) in players where state == .idle { players[player] = .skipped }
        }
        if step == .audio, audio == .idle { audio = .skipped }
        guard let next = Step(rawValue: step.rawValue + 1) else { finish(); return }
        step = next
    }

    /// "Şimdilik geç": izin verilmemiş oynatıcılar ya da sistem sesi "atlandı" olur ve uyarı aynı sayfada görünür
    /// (docs/app_flow.md §2: önce uyarı, sonra devam). Atlanacak bir şey kalmadıysa ilerler. (M7-T4 elle test bulgusu:
    /// düğme hemen ilerlediği için uyarı ancak geri dönünce görünüyordu.)
    func skip() {
        switch step {
        case .automation where players.values.contains(.idle):
            for (player, state) in players where state == .idle { players[player] = .skipped }
        case .audio where audio == .idle:
            audio = .skipped
        default:
            next()
        }
    }

    /// Bu adımda atlanacak (henüz yanıtlanmamış) izin var mı.
    var canSkip: Bool {
        switch step {
        case .automation: players.values.contains(.idle)
        case .audio: audio == .idle
        default: false
        }
    }

    func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
    }

    /// "İzin ver": oynatıcı çalışıyorsa sistem istemi açılır. Reddedildiyse "Ayarları Aç" önerilir.
    func allow(_ player: PlayerSource) async {
        if players[player] == .denied {
            actions.openAutomationSettings()
            return
        }
        players[player] = .asking
        switch await actions.requestAutomation(player) {
        case .granted: players[player] = .granted
        case .denied: players[player] = .denied
        case .targetNotRunning: players[player] = .notRunning
        case .notDetermined, .unknown: players[player] = .idle
        }
    }

    func allowAudio() {
        actions.requestAudio()
        audio = .requested
    }

    func selectScene(_ id: String) {
        sceneID = id
        actions.selectScene(id)
    }

    func setVisibility(_ mode: VisibilityMode) {
        visibility = mode
        actions.setVisibility(mode)
    }

    func finish() {
        defaults.set(true, forKey: Self.completedKey)
        actions.finished()
    }
}
