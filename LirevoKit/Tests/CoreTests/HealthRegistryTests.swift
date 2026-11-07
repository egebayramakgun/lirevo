// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import Core

private actor StubService: HealthReporting {
    nonisolated let id: SubsystemID
    var health: HealthState

    init(_ id: SubsystemID, _ health: HealthState = .ok) {
        self.id = id
        self.health = health
    }

    func set(_ state: HealthState) { health = state }
}

@Suite struct HealthRegistryTests {
    @Test func snapshotKeepsRegistrationOrder() async {
        let registry = HealthRegistry()
        await registry.register(StubService(.music))
        await registry.register(StubService(.spotify, .degraded(reason: "timeouts")))
        await registry.register(StubService(.persistence))

        let snapshot = await registry.snapshot()
        #expect(snapshot.map(\.id) == [.music, .spotify, .persistence])
        #expect(snapshot[1].state == .degraded(reason: "timeouts"))
    }

    @Test func snapshotReflectsCurrentServiceState() async {
        let registry = HealthRegistry()
        let service = StubService(.lyrics)
        await registry.register(service)
        #expect(await registry.snapshot().first?.state == .ok)

        await service.set(.unavailable(reason: "network"))
        #expect(await registry.snapshot().first?.state == .unavailable(reason: "network"))
    }

    @Test func reRegisteringReplacesInPlace() async {
        let registry = HealthRegistry()
        await registry.register(StubService(.spotify))
        await registry.register(StubService(.music))
        await registry.register(StubService(.spotify, .disabled))

        let snapshot = await registry.snapshot()
        #expect(snapshot.map(\.id) == [.spotify, .music])
        #expect(snapshot.first?.state == .disabled)
    }

    @Test func unregisterRemoves() async {
        let registry = HealthRegistry()
        await registry.register(StubService(.spotify))
        await registry.register(StubService(.music))
        await registry.unregister(.spotify)
        #expect(await registry.registeredIDs == [.music])
    }

    @Test func attentionOnlyForUnavailable() {
        let calm = [HealthEntry(id: .spotify, state: .degraded(reason: "x")), HealthEntry(id: .music, state: .disabled)]
        #expect(!calm.needsAttention)
        #expect((calm + [HealthEntry(id: .lyrics, state: .unavailable(reason: "y"))]).needsAttention)
        #expect(![HealthEntry]().needsAttention)
    }
}
