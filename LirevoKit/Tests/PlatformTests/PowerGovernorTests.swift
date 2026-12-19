// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import os
import Testing
@testable import Platform

struct PowerGovernorTests {
    @Test func budgetTableFollowsPriority() {
        func b(_ s: PowerConditions.Source, low: Bool = false, _ t: ProcessInfo.ThermalState = .nominal,
               smooth: Bool = true) -> PowerBudget {
            PowerBudget.budget(for: PowerConditions(source: s, lowPowerMode: low, thermal: t, smooth: smooth))
        }
        #expect(b(.ac) == .ac && PowerBudget.ac.maxFramesPerSecond == 60)
        // M8-T1: fişte "Verimli" (varsayılan) 30 fps; pilde seçim etkisiz.
        #expect(b(.ac, smooth: false) == .acEfficient && PowerBudget.acEfficient.maxFramesPerSecond == 30)
        #expect(b(.battery, smooth: true) == .battery && b(.ac, low: true, smooth: true) == .lowPower)
        #expect(PowerConditions(source: .ac, lowPowerMode: false, thermal: .nominal).smooth == false)
        #expect(b(.battery) == .battery && PowerBudget.battery.maxFramesPerSecond == 30)   // kabul ölçütü: pilde 30 fps
        #expect(b(.ac, low: true) == .lowPower && b(.battery, low: true) == .lowPower)
        #expect(PowerBudget.lowPower.maxFramesPerSecond == 24 && PowerBudget.lowPower.limitGlow)
        #expect(b(.ac, .fair) == .ac)
        #expect(b(.battery, low: true, .serious) == .thermal && b(.ac, .critical) == .thermal)
        #expect(PowerBudget.thermal.staticRim)
    }

    @Test func publishesInitialAndChangedBudgetsAndThermalHealth() async throws {
        let bus = EventBus()
        let budgets = bus.subscribe(to: PowerBudget.self)
        let healths = bus.subscribe(to: HealthChanged.self)
        let state = OSAllocatedUnfairLock(initialState: PowerConditions(source: .ac, lowPowerMode: false, thermal: .nominal, smooth: true))
        let governor = PowerGovernor(eventBus: bus, read: { state.withLock { $0 } })
        var budgetIterator = budgets.makeAsyncIterator()
        var healthIterator = healths.makeAsyncIterator()
        await governor.start()
        defer { Task { await governor.stop() } }
        #expect(await budgetIterator.next() == .ac)
        #expect(await healthIterator.next()?.state == .ok)
        #expect(governor.currentBudget == .ac)

        state.withLock { $0.source = .battery }
        await governor.refresh()
        #expect(await budgetIterator.next() == .battery)
        #expect(await healthIterator.next()?.state == .ok)              // açıklama (fps) yenilensin diye yine yayınlanır
        #expect(governor.currentBudget == .battery)

        await governor.refresh()                                        // değişiklik yok → yayın yok
        state.withLock { $0.thermal = .serious }
        await governor.refresh()
        #expect(await budgetIterator.next() == .thermal)
        #expect(await healthIterator.next()?.state == .degraded(reason: PowerGovernor.HealthReason.thermal))
        #expect(await governor.health == .degraded(reason: "thermal"))
    }

    @Test func readsRealConditionsWithoutCrashing() {
        let c = PowerConditions.current()
        #expect([.ac, .battery].contains(c.source))
    }
}

@MainActor
struct ScreenSleepMonitorTests {
    @Test func publishesOnlyChanges() async {
        let bus = EventBus()
        let events = bus.subscribe(to: ScreenSleepChanged.self)
        var iterator = events.makeAsyncIterator()
        let monitor = ScreenSleepMonitor(eventBus: bus)
        monitor.set(false)                       // zaten uyanık: yayın yok
        monitor.set(true)
        monitor.set(true)
        monitor.set(false)
        #expect(await iterator.next() == ScreenSleepChanged(isAsleep: true))
        #expect(await iterator.next() == ScreenSleepChanged(isAsleep: false))
    }
}
