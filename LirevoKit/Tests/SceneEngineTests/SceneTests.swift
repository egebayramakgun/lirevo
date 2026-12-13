// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import SceneEngine

/// M6-T3 şema testleri (docs/backend_schema.md §4).
struct SceneFileTests {
    /// Belgedeki örnek dosya.
    static let example = """
    {
      "schema": 1, "id": "user.7f3c2a", "name": "Gece sürüşü", "builtin": false,
      "lyrics": { "enabled": true, "style": "fisheye", "font": "sfProRounded", "weight": "semibold", "size": "L",
                  "position": "center", "icons": { "enabled": true, "preferEmoji": false },
                  "translation": { "enabled": false, "targetLang": "tr" }, "romanize": false },
      "rim": { "enabled": true, "animation": "lyricReactive", "gradient": { "stops": 2, "ratio": 0.6 }, "thickness": 12,
               "glow": 55, "intensity": 80, "softFlash": true, "flashLimit": true },
      "card": { "show": "lockedAndStage", "position": "bottomCenter", "size": "compact", "controls": true },
      "color": { "mode": "album", "saturationBoost": 0.0,
                 "manual": { "lyric": "#F5F5F7", "highlight": "#FF6B9A", "secondary": "#8E8E93", "rimPrimary": "#FF6B9A",
                             "rimSecondary": "#6B8BFF" } },
      "motion": { "beatWeight": 0.7, "wordWeight": 0.4, "drift": true }
    }
    """

    func decode(_ json: String) throws -> Scene { try Scene.decode(Data(json.utf8)) }

    @Test func documentExampleDecodes() throws {
        let scene = try decode(Self.example)
        #expect(scene.id == "user.7f3c2a" && scene.name == "Gece sürüşü" && !scene.builtin)
        #expect(scene.lyrics.style == .fisheye && scene.lyrics.translation.targetLang == "tr")
        #expect(scene.rim.animation == .lyricReactive && scene.rim.thickness == 12 && scene.rim.gradient.ratio == 0.6)
        #expect(scene.card.show == .lockedAndStage && scene.color.manual.rimSecondary == "#6B8BFF")
        #expect(scene.motion.wordWeight == 0.4)
    }

    @Test func roundTripIsStable() throws {
        let scene = try decode(Self.example)
        let again = try Scene.decode(try scene.encoded())
        #expect(again == scene)
        #expect(try again.encoded() == (try scene.encoded()))
    }

    /// Eksik alanlar varsayılanla dolar (yalnız `id` zorunlu).
    @Test func missingFieldsUseDefaults() throws {
        let scene = try decode(#"{"id": "user.min", "rim": {"thickness": 20}, "lyrics": {"icons": {}}}"#)
        #expect(scene.schema == 1 && scene.name.isEmpty && !scene.builtin)
        #expect(scene.rim.thickness == 20 && scene.rim.glow == 55 && scene.rim.animation == .musicSync)
        #expect(scene.lyrics == Scene.Lyrics() && scene.card == Scene.Card() && scene.motion == Scene.Motion())
    }

    /// Bilinmeyen alanlar yok sayılır (ileri uyumluluk), iç içe olanlar dahil.
    @Test func unknownFieldsAreIgnored() throws {
        let scene = try decode(#"{"id": "user.u", "future": [1, 2], "rim": {"thickness": 8, "sparkle": true}, "card": {"blur": 3}}"#)
        #expect(scene.rim.thickness == 8 && scene.card == Scene.Card())
    }

    /// Yüksek sürüm reddedilir, içeriği geçersiz olsa da sürüm hatası önce gelir.
    @Test func higherSchemaIsRejected() {
        #expect(throws: SceneFileError.unsupportedSchema(2)) { try decode(#"{"schema": 2, "id": "user.n"}"#) }
        #expect(throws: SceneFileError.unsupportedSchema(9)) {
            try decode(#"{"schema": 9, "id": "user.n", "lyrics": {"style": "hologram"}, "rim": {"thickness": 500}}"#)
        }
    }

    @Test func invalidValuesNameTheField() {
        #expect(throws: SceneFileError.invalid(["rim.thickness", "motion.beatWeight"])) {
            try decode(#"{"id": "user.i", "rim": {"thickness": 0}, "motion": {"beatWeight": 1.5}}"#)
        }
        #expect(throws: SceneFileError.invalid(["rim.glow", "rim.gradient.stops", "color.manual.highlight"])) {
            try decode(#"{"id": "user.i", "rim": {"glow": 101, "gradient": {"stops": 3}}, "color": {"manual": {"highlight": "pink"}}}"#)
        }
        #expect(throws: SceneFileError.invalid(["lyrics.style"])) { try decode(#"{"id": "user.i", "lyrics": {"style": "hologram"}}"#) }
        #expect(throws: SceneFileError.invalid(["rim.animation"])) { try decode(#"{"id": "user.i", "rim": {"animation": "strobe"}}"#) }
    }

    /// Kaldırılan Fisheye Visual eski dosyalarda Fisheye olarak okunur.
    @Test func legacyFisheyeVisualReadsAsFisheye() throws {
        let scene = try decode(#"{"id": "user.old", "lyrics": {"style": "fisheyeVisual"}}"#)
        #expect(scene.lyrics.style == .fisheye)
        #expect(LirevoScene.Lyrics.Style(setting: "fisheyeVisual") == .fisheye && LirevoScene.Lyrics.Style(setting: "bogus") == nil)
    }

    @Test func unreadableFiles() {
        #expect(throws: SceneFileError.unreadable) { try decode("not json") }
        #expect(throws: SceneFileError.unreadable) { try decode(#"{"name": "no id"}"#) }
        #expect(throws: SceneFileError.unreadable) { try decode(#"{"id": "user.t", "rim": {"thickness": "thick"}}"#) }
    }

    /// Hazır sahneler (docs/ui_ux_brief.md §6.1): geçerli, kimlikler benzersiz, tablodaki stil ve ışık.
    @Test func builtinsMatchTheBrief() {
        #expect(Scene.builtins.allSatisfy { $0.validationErrors().isEmpty && $0.builtin && $0.id.hasPrefix("builtin.") })
        #expect(Set(Scene.builtins.map(\.id)).count == 4)
        #expect(Scene.cinema.lyrics.style == .fisheye && Scene.cinema.rim.thickness == 6 && Scene.cinema.rim.glow == 40
            && Scene.cinema.rim.animation == .lyricReactive)
        #expect(Scene.club.lyrics.style == .ship && Scene.club.rim.thickness == 40 && Scene.club.rim.glow == 80
            && Scene.club.color.saturationBoost == 0.15)
        #expect(Scene.quiet.lyrics.style == .visual && Scene.quiet.rim.thickness == 2 && Scene.quiet.rim.animation == .breathe)
        #expect(!Scene.focus.lyrics.enabled && Scene.focus.rim.thickness == 4 && Scene.focus.rim.animation == .idle)
        #expect(Scene.defaultID == "builtin.cinema")
    }
}

struct SceneStoreTests {
    func makeStore() -> (SceneStore, URL, String, EventBus) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "scenes-\(UUID().uuidString)")
        let name = "SceneStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let bus = EventBus()
        return (SceneStore(folder: folder, defaults: defaults, eventBus: bus), folder, name, bus)
    }

    @Test func builtinsFirstAndReadOnly() async throws {
        let (store, folder, _, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await store.all().map(\.id) == Scene.builtins.map(\.id))
        await #expect(throws: SceneStoreError.builtinIsReadOnly) { try await store.save(Scene.cinema) }
        await #expect(throws: SceneStoreError.builtinIsReadOnly) { try await store.delete(id: "builtin.club") }
    }

    @Test func duplicateSaveAndActive() async throws {
        let (store, folder, suite, bus) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let changes = bus.subscribe(to: SceneChanged.self)
        #expect(await store.active() == Scene.cinema)                 // varsayılan
        let copy = try await store.duplicate(Scene.club)
        #expect(copy.id.hasPrefix("user.") && !copy.builtin && copy.name == "Club 2" && copy.rim == Scene.club.rim)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "\(copy.id).lirevoscene").path))
        #expect(try await store.duplicate(Scene.club).name == "Club 3")

        try await store.setActive(id: copy.id)
        #expect(UserDefaults(suiteName: suite)?.string(forKey: SceneStore.activeKey) == copy.id)
        var edited = copy
        edited.rim.thickness = 30
        try await store.save(edited)
        var it = changes.makeAsyncIterator()
        #expect(await it.next()?.scene == copy)
        #expect(await it.next()?.scene.rim.thickness == 30)          // etkin sahne kaydedilince olay
        #expect(await store.active().rim.thickness == 30)

        try await store.delete(id: copy.id)                           // etkin silinince Sinema
        #expect(await store.active() == Scene.cinema)
        await #expect(throws: SceneStoreError.notFound) { try await store.setActive(id: "user.none") }
    }

    @Test func importAssignsIDsAndRejectsBadFiles() async throws {
        let (store, folder, _, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tmp = FileManager.default.temporaryDirectory.appending(path: "import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let file = tmp.appending(path: "Gece.lirevoscene")
        try Data(SceneFileTests.example.utf8).write(to: file)
        let first = try await store.importScene(from: file)
        #expect(first.id == "user.7f3c2a" && first.name == "Gece sürüşü")
        let second = try await store.importScene(from: file)          // aynı kimlik → yeni kimlik, benzersiz ad
        #expect(second.id != first.id && second.name == "Gece sürüşü 2")

        // Hazır sahne kimliğiyle gelen dosya kullanıcı sahnesi olur.
        let exported = tmp.appending(path: "Cinema.lirevoscene")
        try await store.export(Scene.cinema, to: exported)
        let cinema = try await store.importScene(from: exported)
        #expect(cinema.id.hasPrefix("user.") && !cinema.builtin && cinema.lyrics == Scene.cinema.lyrics && cinema.name == "Cinema 2")

        let future = tmp.appending(path: "Future.lirevoscene")
        try Data(#"{"schema": 2, "id": "user.f"}"#.utf8).write(to: future)
        await #expect(throws: SceneFileError.unsupportedSchema(2)) { try await store.importScene(from: future) }

        // Klasördeki bozuk dosya listeyi bozmaz.
        try Data("broken".utf8).write(to: folder.appending(path: "user.bad.lirevoscene"))
        #expect(await store.all().count == 4 + 3)
    }
}
