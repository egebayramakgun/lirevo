// SPDX-License-Identifier: GPL-3.0-or-later

import AppIntents
import Foundation
import SceneEngine

/// App Intents (M7-T6, prd N-06): Kestirmeler, Siri ve Spotlight için eylemler. Uygulama durumu `IntentBridge`
/// üzerinden.
///
/// `openAppWhenRun`: kapalı uygulamayı sistem arka planda başlatınca süreç olay ve çizim almıyordu (menü açılmıyor,
/// ışık çizilmiyor; `setActivationPolicy` yetmedi; M7-T6 elle test). Eylemler uygulamayı normal açtırır; uygulama
/// öne gelince eylem sonunda odak önceki uygulamaya geri verilir (`IntentBridge.returnFocus`).
@MainActor
protocol IntentTarget: AnyObject {
    func intentScenes() async -> [LirevoScene]
    func intentSelectScene(id: String) async -> Bool
    func intentStage(_ action: ToggleAction)
    func intentLight(_ action: ToggleAction)
    /// `nil`: sıradaki stil.
    func intentStyle(_ style: LirevoScene.Lyrics.Style?)
    /// `nil`: sıfırla. Saniye cinsinden değişim.
    func intentSync(by seconds: Double?) -> Double
}

@MainActor
enum IntentBridge {
    static weak var target: (any IntentTarget)?
    /// Eylem uygulamayı öne aldıysa odağı geri vermek için (uygulama ortamı doldurur).
    static var returnFocus: @MainActor () -> Void = {}

    /// Uygulama yeni açıldıysa ortam kurulana kadar en çok 3 sn bekler.
    static func waitForTarget() async throws -> any IntentTarget {
        for _ in 0..<60 {
            if let target {
                // Eylem bittikten hemen sonra (perform dönüşünde) odak geri verilir.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    returnFocus()
                }
                return target
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw IntentError.notReady
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady, sceneNotFound

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "The app isn't ready yet. Try again in a moment."
        case .sceneNotFound: "That scene no longer exists."
        }
    }
}

enum ToggleAction: String, AppEnum {
    case on, off, toggle
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Action"
    static let caseDisplayRepresentations: [ToggleAction: DisplayRepresentation] = [
        .on: "Turn on", .off: "Turn off", .toggle: "Toggle",
    ]
}

enum LyricsStyleChoice: String, AppEnum {
    case ship, fisheye, visual, next
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Lyrics style"
    static let caseDisplayRepresentations: [LyricsStyleChoice: DisplayRepresentation] = [
        .ship: "Ship", .fisheye: "Fisheye", .visual: "Visual", .next: "Next style",
    ]

    var style: LirevoScene.Lyrics.Style? {
        switch self {
        case .ship: .ship
        case .fisheye: .fisheye
        case .visual: .visual
        case .next: nil
        }
    }
}

/// Sahne (hazır ve kullanıcı sahneleri).
struct SceneEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Scene"
    static let defaultQuery = SceneQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ scene: LirevoScene) {
        id = scene.id
        name = scene.localizedName
    }
}

struct SceneQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [SceneEntity] {
        let scenes = await (try IntentBridge.waitForTarget()).intentScenes()
        return scenes.filter { identifiers.contains($0.id) }.map(SceneEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [SceneEntity] {
        await (try IntentBridge.waitForTarget()).intentScenes().map(SceneEntity.init)
    }
}

struct SelectSceneIntent: AppIntent {
    static let title: LocalizedStringResource = "Select Scene"
    static let description = IntentDescription("Switches to a scene: lyrics style, edge light and card together.")
    static let openAppWhenRun = true

    @Parameter(title: "Scene") var scene: SceneEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try await IntentBridge.waitForTarget()
        guard await target.intentSelectScene(id: scene.id) else { throw IntentError.sceneNotFound }
        return .result(dialog: "Switched to \(scene.name).")
    }
}

struct StageModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Stage Mode"
    static let description = IntentDescription("Opens or closes the full-screen Stage Mode.")
    static let openAppWhenRun = true

    @Parameter(title: "Action", default: .on) var action: ToggleAction

    @MainActor
    func perform() async throws -> some IntentResult {
        (try await IntentBridge.waitForTarget()).intentStage(action)
        return .result()
    }
}

struct EdgeLightIntent: AppIntent {
    static let title: LocalizedStringResource = "Edge Light"
    static let description = IntentDescription("Turns the edge light on or off.")
    static let openAppWhenRun = true

    @Parameter(title: "Action", default: .toggle) var action: ToggleAction

    @MainActor
    func perform() async throws -> some IntentResult {
        (try await IntentBridge.waitForTarget()).intentLight(action)
        return .result()
    }
}

struct LyricsStyleIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Lyrics Style"
    static let description = IntentDescription("Sets the lyrics style, or moves to the next one.")
    static let openAppWhenRun = true

    @Parameter(title: "Style", default: .next) var style: LyricsStyleChoice

    @MainActor
    func perform() async throws -> some IntentResult {
        (try await IntentBridge.waitForTarget()).intentStyle(style.style)
        return .result()
    }
}

struct LyricsSyncIntent: AppIntent {
    static let title: LocalizedStringResource = "Adjust Lyrics Sync"
    static let description = IntentDescription("Moves the lyrics earlier or later for the current song (−2 to +2 s), or resets it.")
    static let openAppWhenRun = true

    @Parameter(title: "Milliseconds", default: 100, inclusiveRange: (-2000, 2000)) var milliseconds: Int
    @Parameter(title: "Reset", default: false) var reset: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let value = (try await IntentBridge.waitForTarget()).intentSync(by: reset ? nil : Double(milliseconds) / 1000)
        return .result(dialog: "Lyrics sync: \(String(format: "%+.1f", value)) s")
    }
}

struct LirevoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SelectSceneIntent(), phrases: ["Switch \(.applicationName) scene", "Select a scene in \(.applicationName)"],
                    shortTitle: "Select Scene", systemImageName: "square.grid.2x2")
        AppShortcut(intent: StageModeIntent(), phrases: ["Open \(.applicationName) Stage Mode", "Start Stage Mode in \(.applicationName)"],
                    shortTitle: "Stage Mode", systemImageName: "sparkles.tv")
        AppShortcut(intent: EdgeLightIntent(), phrases: ["Toggle \(.applicationName) light", "Turn the \(.applicationName) edge light on or off"],
                    shortTitle: "Edge Light", systemImageName: "light.panel")
        AppShortcut(intent: LyricsStyleIntent(), phrases: ["Change \(.applicationName) lyrics style", "Next lyrics style in \(.applicationName)"],
                    shortTitle: "Lyrics Style", systemImageName: "text.quote")
    }
}
