// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import Foundation
import Testing
@testable import Platform

@MainActor
final class FakeAssertion: DisplaySleepAssertion {
    var held = false
    var acquires = 0
    func acquire(reason: String) -> Bool { held = true; acquires += 1; return true }
    func release() { held = false }
}

@MainActor
@Suite(.serialized) struct LockAndAwakeTests {
    /// Kilit durumu yalnız değişince yayınlanır; gözlemciler bir kez eklenir.
    @Test func lockMonitorPublishesChangesOnly() async {
        let bus = EventBus()
        let events = bus.subscribe(to: LockStateChanged.self)
        let monitor = LockStateMonitor(eventBus: bus, initiallyLocked: false)
        monitor.start(); monitor.start()
        #expect(monitor.observerCount == 2)
        monitor.set(false)                                           // değişmedi
        monitor.set(true); monitor.set(true); monitor.set(false)
        monitor.stop()
        #expect(monitor.observerCount == 0)
        bus.finishAll()
        var seen: [Bool] = []
        for await e in events { seen.append(e.isLocked) }
        #expect(seen == [true, false])
        _ = LockStateMonitor.currentlyLocked()                         // gerçek oturum sözlüğü okunabiliyor
    }

    /// docs/app_flow.md §6 kuralı: çalıyor ∧ hedef görünür ∧ kilitli değil ∧ ekran uyanık.
    @Test func keepAwakeRule() async throws {
        let fake = FakeAssertion()
        let awake = DisplayAwake(assertion: fake, releaseDelay: .milliseconds(120))
        awake.setPlaying(true)
        #expect(!fake.held)                                          // hedef yok
        awake.setTargetsVisible(true)
        #expect(fake.held && awake.isHolding)

        awake.setPlaying(false)                                      // duraklat: hemen bırakılmaz
        #expect(fake.held)
        try await Task.sleep(for: .milliseconds(40))
        awake.setPlaying(true)                                       // gecikme içinde devam: iptal
        try await Task.sleep(for: .milliseconds(200))
        #expect(fake.held && fake.acquires == 1)
        awake.setPlaying(false)
        try await Task.sleep(for: .milliseconds(250))
        #expect(!fake.held)                                          // gecikmeden sonra bırakıldı

        awake.setPlaying(true)
        #expect(fake.held)
        awake.setLocked(true)
        #expect(!fake.held)                                          // kilitte hemen
        awake.setLocked(false)
        #expect(fake.held)
        awake.setScreensAsleep(true)
        #expect(!fake.held)
        awake.setScreensAsleep(false)
        awake.setTargetsVisible(false)
        #expect(!fake.held)                                          // hedef kalmadı
        awake.setTargetsVisible(true)
        awake.enabled = false
        #expect(!fake.held)
        awake.enabled = true
        #expect(fake.held)
        awake.stop()
        #expect(!fake.held)
    }

    /// M6-T4 kabul ölçütü: 50 kilit/aç döngüsünde gerçek IOKit iddiası sızmıyor, gözlemciler birikmiyor.
    @Test func fiftyLockCyclesDoNotLeak() async {
        let bus = EventBus()
        let baseline = IOKitDisplaySleepAssertion.processAssertionCount()
        let monitor = LockStateMonitor(eventBus: bus, initiallyLocked: false)
        let awake = DisplayAwake(assertion: IOKitDisplaySleepAssertion(), releaseDelay: .milliseconds(50))
        awake.setPlaying(true)
        awake.setTargetsVisible(true)
        #expect(IOKitDisplaySleepAssertion.processAssertionCount() == baseline + 1)
        for _ in 0..<50 {
            monitor.start()
            monitor.set(true); awake.setLocked(monitor.isLocked)
            #expect(IOKitDisplaySleepAssertion.processAssertionCount() == baseline)
            monitor.set(false); awake.setLocked(monitor.isLocked)
            #expect(IOKitDisplaySleepAssertion.processAssertionCount() == baseline + 1)
            monitor.stop()
        }
        #expect(monitor.observerCount == 0)
        awake.stop()
        #expect(IOKitDisplaySleepAssertion.processAssertionCount() == baseline)
        bus.finishAll()
    }
}
