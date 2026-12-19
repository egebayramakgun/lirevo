// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import LockScreenBridge
import Testing
@testable import Lirevo

/// M9-T4: kilit ekranı host'u — kilitlenince alan + pencereler, sonradan gelen pencereler, kilit açılınca temizlik,
/// alan açılamazsa geri düşme ve tek seferlik bildirim.
@MainActor
struct LockScreenHostTests {
    typealias FakeBridge = LockScreenActivationTests.FakeBridge

    func make(_ bridge: FakeBridge, enabled: Bool = true, defaults: UserDefaults = freshDefaults()) -> (LockScreenHost, Log) {
        let host = LockScreenHost(bridge: bridge, defaults: defaults, osBuild: "B1")
        let log = Log()
        host.isEnabled = { enabled }
        host.windowNumbers = { log.windows }
        host.onLockChange = { log.events.append("lockScreen \($0)") }
        host.onUnlock = { log.events.append("unlock") }
        host.onFallback = { log.events.append("fallback") }
        return (host, log)
    }

    final class Log {
        var windows = [10, 11]
        var events: [String] = []
    }

    @Test func lockMovesWindowsAndUnlockCleansUp() {
        let bridge = FakeBridge(), defaults = freshDefaults()
        let (host, log) = make(bridge, defaults: defaults)
        host.lockChanged(true)
        #expect(bridge.spaces.count == 1 && bridge.spaces[0].added == [10, 11])
        #expect(log.events == ["lockScreen true"])
        log.windows = [10, 11, 12, 0]                 // kilitliyken kurulan pencere; 0 yok sayılır
        host.sync()
        host.sync()
        #expect(bridge.spaces[0].added == [10, 11, 12])
        host.lockChanged(true)                         // tekrar eden olay etkisiz
        #expect(bridge.spaces.count == 1)
        #expect(defaults.string(forKey: LockScreenHost.sessionMarkerKey) == "B1")    // kilit sürerken işaret
        host.lockChanged(false)
        #expect(defaults.string(forKey: LockScreenHost.sessionMarkerKey) == nil)
        #expect(bridge.spaces[0].destroyed && host.space == nil)
        #expect(log.events == ["lockScreen true", "lockScreen false", "unlock"])
    }

    @Test func disabledDoesNothing() {
        let bridge = FakeBridge()
        let (host, log) = make(bridge, enabled: false)
        host.lockChanged(true)
        host.lockChanged(false)
        #expect(bridge.spaces.isEmpty && log.events.isEmpty)
    }

    @Test func spaceFailureFallsBackOnceWithNotice() {
        let bridge = FakeBridge()
        bridge.error = .spaceCreationFailed
        let defaults = freshDefaults()
        let (host, log) = make(bridge, defaults: defaults)
        host.lockChanged(true)
        #expect(log.events == ["fallback"])
        #expect(defaults.string(forKey: LockScreenHost.sessionMarkerKey) == nil)    // alan yok: işaret kalmaz
        host.lockChanged(false)
        #expect(log.events == ["fallback"])            // alan yoktu: temizlik yok
        #expect(host.takeFallbackNotice())
        #expect(!host.takeFallbackNotice())            // tek seferlik
    }
}
