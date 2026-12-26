// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import LockScreenBridge

/// M9-T2: uygunluk sırası (docs/app_flow.md §7): allowlist → uzak kapatma → semboller → önceki öz-test.
struct LockScreenEligibilityTests {
    let verified: Set<String> = ["26B131"]

    func verdict(build: String = "26B131", enabled: Bool = true, support: LockScreenBridge.Support = .available,
                 probe: LockScreenEligibility.Probe? = nil) -> LockScreenEligibility.Verdict {
        LockScreenEligibility.evaluate(osBuild: build, featureEnabled: enabled, support: support, previousProbe: probe,
                                       verified: verified)
    }

    @Test func eligibleOnVerifiedBuild() {
        #expect(verdict() == .eligible && verdict().isEligible)
        #expect(verdict(probe: .ok) == .eligible)
    }

    @Test func firstBlockerWins() {
        #expect(verdict(build: "26C62", enabled: false, support: .unsupported(missing: ["x"])) == .osNotVerified(build: "26C62"))
        #expect(verdict(enabled: false, support: .unsupported(missing: ["x"])) == .disabledRemotely)
        #expect(verdict(support: .unsupported(missing: ["SLSSpaceCreate"]), probe: .failed(detail: nil))
                == .unsupported(missing: ["SLSSpaceCreate"]))
        #expect(verdict(probe: .failed(detail: "space 0")) == .probeFailed(detail: "space 0"))
        #expect(verdict(build: "") == .osNotVerified(build: ""))       // build okunamadı
    }

    /// Uzak kapatma FeatureFlags üzerinden: `blockedOSBuilds` bu build'i içeriyorsa bayrak kapanır.
    @Test func remoteBlockFlowsThroughFlags() throws {
        let json = #"{"schema":1,"features":{"lockScreenBridge":{"blockedOSBuilds":["26B131"]}}}"#
        let flags = FeatureFlags(enabled: [.lockScreenBridge]).applying(remoteData: Data(json.utf8), osBuild: "26B131", appVersion: "1.0.0")
        #expect(verdict(enabled: flags[.lockScreenBridge]) == .disabledRemotely)
        let other = FeatureFlags(enabled: [.lockScreenBridge]).applying(remoteData: Data(json.utf8), osBuild: "26B999", appVersion: "1.0.0")
        #expect(other[.lockScreenBridge])
    }

    @Test func allowlistContainsSpikeBuild() {
        #expect(LockScreenEligibility.verifiedBuilds.isSuperset(of: ["26B131", "26C62", "26C91"]))
    }
}
