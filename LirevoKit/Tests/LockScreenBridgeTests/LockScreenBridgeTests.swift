// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Testing
@testable import LockScreenBridge

/// M9-T1: SkyLight köprüsü — eksik sembolde desteklenmeme (çökmeden), alan yaşam döngüsü (sahte API ile) ve bu
/// Mac'te gerçek sembollerin çözülmesi. Gerçek alan testte oluşturulmaz (kilit ekranı davranışı elle doğrulanır).
@MainActor
struct LockScreenBridgeTests {
    /// Çağrıları kaydeden sahte API.
    final class Recorder: @unchecked Sendable {
        var calls: [String] = []
        var nextSpace: UInt64 = 42
    }

    static func fake(_ r: Recorder) -> SkyLightAPI {
        SkyLightAPI(
            mainConnection: { r.calls.append("main"); return 7 },
            spaceCreate: { r.calls.append("create \($0)"); return r.nextSpace },
            spaceSetAbsoluteLevel: { r.calls.append("level \($1) \($2)") },
            showSpaces: { r.calls.append("show \($1)") },
            hideSpaces: { r.calls.append("hide \($1)") },
            addWindows: { r.calls.append("add \($1) \($2)") },
            spaceDestroy: { r.calls.append("destroy \($1)") })
    }

    @Test func missingSymbolsAreUnsupported() {
        let partial: SkyLightAPI.Resolver = { $0 == "SLSSpaceDestroy" ? nil : UnsafeMutableRawPointer(bitPattern: 0x1000) }
        guard case let .missing(names) = SkyLightAPI.load(resolver: partial) else { Issue.record("yüklenmemeliydi"); return }
        #expect(names == ["SLSSpaceDestroy"])
        #expect(SkyLightAPI.load(resolver: nil).isMissing)

        let bridge = LockScreenBridge(load: .missing(["SLSSpaceDestroy"]))
        #expect(bridge.support == .unsupported(missing: ["SLSSpaceDestroy"]))
        #expect(bridge.health.needsAttention)
        #expect(throws: LockScreenBridge.BridgeError.unsupported(missing: ["SLSSpaceDestroy"])) { try bridge.makeSpace() }
    }

    @Test func spaceLifecycle() throws {
        let r = Recorder()
        let bridge = LockScreenBridge(load: .loaded(Self.fake(r)))
        #expect(bridge.support == .available && bridge.health == .disabled)
        let space = try bridge.makeSpace()
        #expect(space.id == 42)
        #expect(r.calls == ["main", "create 7", "level 42 400", "show [42]"])
        space.add(windowNumbers: [101, 102])
        space.add(windowNumbers: [])
        space.hide()
        space.hide()                                  // tekrar etkisiz
        space.show()
        space.destroy()
        space.destroy()                               // bir kez
        space.add(windowNumbers: [103])               // kaldırıldıktan sonra etkisiz
        #expect(r.calls.suffix(5) == ["add 42 [101, 102]", "hide [42]", "show [42]", "hide [42]", "destroy 42"])
        #expect(space.isDestroyed)
    }

    @Test func zeroSpaceIsAnError() {
        let r = Recorder()
        r.nextSpace = 0
        let bridge = LockScreenBridge(load: .loaded(Self.fake(r)))
        #expect(throws: LockScreenBridge.BridgeError.spaceCreationFailed) { try bridge.makeSpace() }
        #expect(!r.calls.contains { $0.hasPrefix("level") })
    }

    /// Bu Mac'te (S5'te doğrulanan macOS) semboller çözülür. Başka sürümlerde eksikse test yalnız raporlar.
    @Test func systemSymbolsResolveHere() {
        switch SkyLightAPI.load() {
        case .loaded: break
        case let .missing(names): Issue.record("Bu Mac'te SkyLight sembolleri eksik: \(names)")
        }
    }
}

extension SkyLightAPI.LoadResult {
    var isMissing: Bool { if case .missing = self { true } else { false } }
}
