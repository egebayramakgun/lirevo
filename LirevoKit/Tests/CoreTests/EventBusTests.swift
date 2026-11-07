// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Core

private struct Number: BusEvent, Equatable { let value: Int }
private struct Word: BusEvent, Equatable { let text: String }
private struct Burst: BusEvent, Equatable {
    static var bufferLimit: Int { 3 }
    let value: Int
}

private struct ConsumerFailure: Error {}

/// Koşul sağlanana kadar kısa aralıklarla bekler.
private func eventually(timeout: Duration = .seconds(2), _ condition: @Sendable () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

private func collect<Event: BusEvent>(_ stream: AsyncStream<Event>, count: Int) async -> [Event] {
    var result: [Event] = []
    for await event in stream.prefix(count) {
        result.append(event)
    }
    return result
}

@Suite struct EventBusTests {
    @Test func deliversEventsInPublishOrder() async {
        let bus = EventBus()
        let stream = bus.subscribe(to: Number.self)
        for value in 1...5 { bus.publish(Number(value: value)) }
        let received = await collect(stream, count: 5)
        #expect(received.map(\.value) == [1, 2, 3, 4, 5])
    }

    @Test func everySubscriberReceivesEveryEvent() async {
        let bus = EventBus()
        let first = bus.subscribe(to: Number.self)
        let second = bus.subscribe(to: Number.self)
        #expect(bus.subscriberCount(for: Number.self) == 2)
        for value in 1...3 { bus.publish(Number(value: value)) }
        #expect(await collect(first, count: 3).map(\.value) == [1, 2, 3])
        #expect(await collect(second, count: 3).map(\.value) == [1, 2, 3])
    }

    @Test func subscribersOnlySeeTheirEventType() async {
        let bus = EventBus()
        let numbers = bus.subscribe(to: Number.self)
        bus.publish(Word(text: "ignored"))
        bus.publish(Number(value: 7))
        #expect(await collect(numbers, count: 1) == [Number(value: 7)])
        #expect(bus.subscriberCount(for: Word.self) == 0)
    }

    @Test func doesNotReplayEventsPublishedBeforeSubscribing() async {
        let bus = EventBus()
        bus.publish(Number(value: 1))
        let stream = bus.subscribe(to: Number.self)
        bus.publish(Number(value: 2))
        #expect(await collect(stream, count: 1) == [Number(value: 2)])
    }

    @Test func publishingWithoutSubscribersIsANoOp() {
        let bus = EventBus()
        bus.publish(Number(value: 1))
        #expect(bus.droppedEventCount(for: Number.self) == 0)
    }

    @Test func cancellingTheConsumerRemovesTheSubscription() async {
        let bus = EventBus()
        let stream = bus.subscribe(to: Number.self)
        let consumer = Task {
            for await _ in stream {}
        }
        #expect(bus.subscriberCount(for: Number.self) == 1)
        consumer.cancel()
        #expect(await eventually { bus.subscriberCount(for: Number.self) == 0 })
    }

    @Test func slowSubscriberKeepsNewestAndCountsDrops() async {
        let bus = EventBus()
        let slow = bus.subscribe(to: Burst.self)                     // tampon: 3
        let roomy = bus.subscribe(to: Burst.self, bufferLimit: 100)
        for value in 1...10 { bus.publish(Burst(value: value)) }

        #expect(await collect(slow, count: 3).map(\.value) == [8, 9, 10])
        #expect(await collect(roomy, count: 10).map(\.value) == Array(1...10))
        #expect(bus.droppedEventCount(for: Burst.self) == 7)
    }

    @Test func failingConsumerDoesNotAffectOthers() async throws {
        let bus = EventBus()
        let healthy = bus.subscribe(to: Number.self)
        // Akışın tek sahibi tüketici görevi: görev bitince abonelik kalkar.
        let failingTask = Task { [failing = bus.subscribe(to: Number.self)] in
            for await _ in failing { throw ConsumerFailure() }
        }
        #expect(bus.subscriberCount(for: Number.self) == 2)
        bus.publish(Number(value: 1))
        await #expect(throws: ConsumerFailure.self) { try await failingTask.value }
        #expect(await eventually { bus.subscriberCount(for: Number.self) == 1 })

        bus.publish(Number(value: 2))
        bus.publish(Number(value: 3))
        #expect(await collect(healthy, count: 3).map(\.value) == [1, 2, 3])
    }

    @Test func concurrentPublishersLoseNothing() async {
        let bus = EventBus()
        let stream = bus.subscribe(to: Number.self, bufferLimit: 10_000)
        await withTaskGroup(of: Void.self) { group in
            for publisher in 0..<8 {
                group.addTask {
                    for index in 0..<100 { bus.publish(Number(value: publisher * 1_000 + index)) }
                }
            }
        }
        let received = await collect(stream, count: 800)
        #expect(Set(received.map(\.value)).count == 800)
        #expect(bus.droppedEventCount(for: Number.self) == 0)
    }

    @Test func finishAllEndsStreamsAndRejectsNewSubscriptions() async {
        let bus = EventBus()
        let stream = bus.subscribe(to: Number.self)
        bus.finishAll()
        bus.publish(Number(value: 1))
        #expect(await collect(stream, count: 1).isEmpty)

        let late = bus.subscribe(to: Number.self)
        #expect(await collect(late, count: 1).isEmpty)
        #expect(bus.subscriberCount(for: Number.self) == 0)
    }

    @Test func carriesHealthChangedEvents() async {
        let bus = EventBus()
        let stream = bus.subscribe(to: HealthChanged.self)
        let event = HealthChanged(subsystem: .systemAudio, state: .degraded(reason: "permission denied"))
        bus.publish(event)
        #expect(await collect(stream, count: 1) == [event])
    }
}
