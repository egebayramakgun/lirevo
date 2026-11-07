// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import Core

@Suite struct HealthStateTests {
    @Test func operationalStates() {
        #expect(HealthState.ok.isOperational)
        #expect(HealthState.degraded(reason: "timeout").isOperational)
        #expect(!HealthState.unavailable(reason: "no permission").isOperational)
        #expect(!HealthState.disabled.isOperational)
    }

    @Test func onlyUnavailableNeedsAttention() {
        #expect(HealthState.unavailable(reason: "x").needsAttention)
        #expect(!HealthState.ok.needsAttention)
        #expect(!HealthState.degraded(reason: "x").needsAttention)
        #expect(!HealthState.disabled.needsAttention)
    }

    @Test func labelsAndReasons() {
        #expect(HealthState.degraded(reason: "slow").label == "degraded")
        #expect(HealthState.degraded(reason: "slow").reason == "slow")
        #expect(HealthState.ok.reason == nil)
    }

    @Test func reporterConformanceWorksWithActors() async {
        actor FakeService: HealthReporting {
            nonisolated let id = SubsystemID.lyrics
            private(set) var health: HealthState = .ok
            func fail() { health = .unavailable(reason: "network") }
        }
        let service = FakeService()
        #expect(await service.health == .ok)
        await service.fail()
        let reporter: any HealthReporting = service
        #expect(await reporter.health == .unavailable(reason: "network"))
        #expect(reporter.id == .lyrics)
    }

    @Test func subsystemIDsAreUnique() {
        let ids: [SubsystemID] = [
            .spotify, .music, .systemAudio, .lyrics, .palette, .rimLight,
            .lockScreen, .power, .persistence, .updates, .capabilities,
        ]
        #expect(Set(ids).count == ids.count)
    }
}

@Suite struct LogTests {
    @Test func subsystemIsTheBundleIdentifier() {
        #expect(Log.subsystem == AppInfo.current.bundleIdentifier)
        #expect(!Log.subsystem.isEmpty)
    }

    @Test func categoriesAreDistinctAndUsable() {
        #expect(Set(LogCategory.allCases.map(\.rawValue)).count == LogCategory.allCases.count)
        for category in LogCategory.allCases {
            Log.logger(category).debug("test \(category.rawValue, privacy: .public)")
        }
    }
}
