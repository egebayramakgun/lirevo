// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
import Core
import Persistence
import NowPlaying
import Lyrics
import Palette
import Analysis
import SceneEngine
import Rendering
import Presentation
import Platform
import Language
import Services
import LockScreenBridge
import Foundation

/// M1-T1: Tüm modüller derleniyor ve birlikte bağlanabiliyor.
@Suite struct ModuleGraphTests {
    @Test func allModulesLink() {
        let names = [
            CoreModule.name, PersistenceModule.name, NowPlayingModule.name, LyricsModule.name,
            PaletteModule.name, AnalysisModule.name, SceneEngineModule.name, RenderingModule.name,
            PresentationModule.name, PlatformModule.name, LanguageModule.name, ServicesModule.name,
            LockScreenBridgeModule.name,
        ]
        #expect(Set(names).count == 13)
    }

    /// M9-T1: private API (SkyLight `SLS…` çağrıları, `dlsym`) yalnız `LockScreenBridge/SkyLightAPI.swift`'te.
    @Test func privateAPIOnlyInBridge() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardized
        let allowed = "LirevoKit/Sources/LockScreenBridge/SkyLightAPI.swift"
        var offenders: [String] = []
        for folder in ["LirevoKit/Sources", "Lirevo"] {
            let base = root.appending(path: folder)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where url.pathExtension == "swift" {
                let path = url.path.replacingOccurrences(of: root.path + "/", with: "")
                guard path != allowed else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains("dlsym(") || text.contains("\"SLS") || text.contains("SkyLight.framework") { offenders.append(path) }
            }
        }
        #expect(offenders.isEmpty, "private API dışarıda: \(offenders)")
    }
}
