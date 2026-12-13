// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation

/// Etkin sahne değişti (docs/backend_schema.md §6 `sceneChanged`).
public struct SceneChanged: BusEvent, Equatable {
    public let scene: Scene
    public init(scene: Scene) { self.scene = scene }
}

extension Scene {
    /// Hazır sahneler (docs/ui_ux_brief.md §6.1). Adlar arayüzde kimlikten yerelleştirilir.
    public static let builtins: [Scene] = [cinema, club, quiet, focus]

    public static let cinema = Scene(
        id: "builtin.cinema", name: "Cinema", builtin: true,
        lyrics: Lyrics(style: .fisheye),
        rim: Rim(animation: .lyricReactive, thickness: 6, glow: 40),
        motion: Motion(beatWeight: 0.5, wordWeight: 0.4))

    public static let club = Scene(
        id: "builtin.club", name: "Club", builtin: true,
        lyrics: Lyrics(style: .ship),
        rim: Rim(animation: .musicSync, thickness: 40, glow: 80, intensity: 90),
        color: Color(saturationBoost: 0.15),
        motion: Motion(beatWeight: 1, wordWeight: 0.4))

    public static let quiet = Scene(
        id: "builtin.quiet", name: "Quiet", builtin: true,
        lyrics: Lyrics(style: .visual),
        rim: Rim(animation: .breathe, thickness: 2, glow: 20, intensity: 60),
        color: Color(saturationBoost: -0.2),
        motion: Motion(beatWeight: 0.3, wordWeight: 0.2, drift: false))

    public static let focus = Scene(
        id: "builtin.focus", name: "Focus", builtin: true,
        lyrics: Lyrics(enabled: false),
        rim: Rim(animation: .idle, thickness: 4, glow: 30, intensity: 70),
        motion: Motion(beatWeight: 0.3, wordWeight: 0.2, drift: false))

    public static let defaultID = cinema.id
}

/// Sahneler: hazırlar (değiştirilemez) + kullanıcı sahneleri (`scenes/<id>.lirevoscene`), etkin sahne
/// (`scene.activeId`). Bozuk dosya listeyi bozmaz, atlanır ve loglanır.
public actor SceneStore {
    public static let activeKey = "scene.activeId"

    private let folder: URL
    private let defaults: UserDefaults
    private let eventBus: EventBus?
    private let logger = Log.logger(.scene)

    public init(folder: URL, defaults: UserDefaults = .standard, eventBus: EventBus? = nil) {
        self.folder = folder
        self.defaults = defaults
        self.eventBus = eventBus
    }

    /// Hazırlar önce, sonra kullanıcı sahneleri ada göre.
    public func all() -> [Scene] {
        Scene.builtins + userScenes().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func scene(id: String) -> Scene? { all().first { $0.id == id } }

    /// Etkin sahne; kayıtlı kimlik yoksa ya da silinmişse Sinema.
    public func active() -> Scene {
        defaults.string(forKey: Self.activeKey).flatMap(scene(id:)) ?? Scene.cinema
    }

    public func setActive(id: String) throws {
        guard let scene = scene(id: id) else { throw SceneStoreError.notFound }
        defaults.set(id, forKey: Self.activeKey)
        eventBus?.publish(SceneChanged(scene: scene))
    }

    /// Kullanıcı sahnesini kaydeder (hazır sahne kaydedilemez; önce çoğaltılır). Etkinse olay yayınlanır.
    public func save(_ scene: Scene) throws {
        guard !scene.builtin, !scene.id.hasPrefix("builtin.") else { throw SceneStoreError.builtinIsReadOnly }
        let errors = scene.validationErrors()
        guard errors.isEmpty else { throw SceneFileError.invalid(errors) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try scene.encoded().write(to: url(for: scene.id), options: .atomic)
        if defaults.string(forKey: Self.activeKey) == scene.id { eventBus?.publish(SceneChanged(scene: scene)) }
    }

    /// Çoğalt: yeni kullanıcı kimliği, ad "<ad> 2" gibi benzersiz, `builtin` kapalı.
    public func duplicate(_ scene: Scene, name: String? = nil) throws -> Scene {
        var copy = scene
        copy.id = Self.newID()
        copy.builtin = false
        copy.name = uniqueName(name ?? scene.name)
        try save(copy)
        return copy
    }

    /// Kullanıcı sahnesini siler; etkinse Sinema'ya dönülür.
    public func delete(id: String) throws {
        guard !id.hasPrefix("builtin.") else { throw SceneStoreError.builtinIsReadOnly }
        try FileManager.default.removeItem(at: url(for: id))
        if defaults.string(forKey: Self.activeKey) == id { try setActive(id: Scene.defaultID) }
    }

    /// İçe aktar: doğrulanır; hazır sahne ya da var olan kimlik çakışırsa yeni kimlik verilir. Kaydedilen sahneyi döndürür.
    public func importScene(from file: URL) throws -> Scene {
        var scene = try Scene.decode(try Data(contentsOf: file))
        scene.builtin = false
        if scene.id.hasPrefix("builtin.") || !scene.id.hasPrefix("user.") || self.scene(id: scene.id) != nil {
            scene.id = Self.newID()
        }
        if scene.name.trimmingCharacters(in: .whitespaces).isEmpty {
            scene.name = file.deletingPathExtension().lastPathComponent
        }
        scene.name = uniqueName(scene.name)
        try save(scene)
        return scene
    }

    /// Dışa aktar (hazır sahne de olur; dosyada `builtin` kapalı yazılır, içe aktarınca kullanıcı sahnesi olur).
    public func export(_ scene: Scene, to file: URL) throws {
        var copy = scene
        copy.builtin = false
        try copy.encoded().write(to: file, options: .atomic)
    }

    // MARK: Yardımcılar

    public static func newID() -> String {
        "user." + String(UInt32.random(in: 0...UInt32.max), radix: 16).leftPadded(to: 8)
    }

    private func url(for id: String) -> URL { folder.appending(path: "\(id).\(Scene.fileExtension)") }

    private func userScenes() -> [Scene] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == Scene.fileExtension }.compactMap { file in
            do {
                var scene = try Scene.decode(try Data(contentsOf: file))
                scene.builtin = false
                return scene
            } catch {
                logger.error("Sahne dosyası okunamadı: \(file.lastPathComponent, privacy: .private), \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(all().map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }
}

public enum SceneStoreError: Error, Equatable, Sendable {
    case builtinIsReadOnly
    case notFound
}

private extension String {
    func leftPadded(to length: Int) -> String { String(repeating: "0", count: max(0, length - count)) + self }
}
