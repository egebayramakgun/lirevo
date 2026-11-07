// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

/// EventBus üzerinden taşınan bir olay (docs/trd.md §3.1, docs/backend_schema.md §6).
///
/// Olay tipleri, onları yayınlayan servisin modülünde tanımlanır (ör. `NowPlaying` modülünde
/// `TrackChanged`). Böylece "her servis yalnız kendi olaylarını yayınlar" kuralı modül
/// sınırlarıyla korunur ve `Core` üst modüllerin modellerini bilmek zorunda kalmaz.
public protocol BusEvent: Sendable {
    /// Bir abonenin tamponunda bekleyebilecek en fazla olay sayısı. Dolarsa en eski olay düşer.
    /// Yüksek frekanslı olaylar (ör. ~94 Hz `AnalysisFrame`) küçük bir değer seçmeli.
    static var bufferLimit: Int { get }
}

public extension BusEvent {
    static var bufferLimit: Int { 64 }
}

/// Tipli, çok aboneli olay omurgası.
///
/// - Her abone kendi `AsyncStream`'ini alır; yavaş veya hata veren bir tüketici yalnız kendi
///   akışını etkiler, yayıncıyı ve diğer aboneleri bekletmez (docs/trd.md §3.1).
/// - Tampon dolarsa o abone için en eski olay düşer ve `droppedEventCount` artar.
/// - Tek bir yayıncının olayları her aboneye yayın sırasıyla ulaşır. Farklı iş parçacıklarından
///   eşzamanlı yayınlar arasında sıra garantisi yoktur.
/// - Abone, akışı tüketen görev iptal edildiğinde veya akışa son referans bırakıldığında otomatik
///   olarak silinir. Akışı saklayıp tüketmeyi bırakan bir abone silinmez ama en fazla
///   `bufferLimit` kadar olay tutar; bu yüzden akışı tüketen görevin içinde tutmak tercih edilir.
/// - Abonelik anından önce yayınlanan olaylar yeni aboneye iletilmez.
///
/// Gerçek zamanlı ses iş parçacığından **çağrılmamalıdır** (kilit kullanır).
public final class EventBus: Sendable {
    private struct Subscriber: Sendable {
        let yield: @Sendable (any BusEvent) -> Bool
        let finish: @Sendable () -> Void
    }

    private struct State {
        var subscribers: [ObjectIdentifier: [UUID: Subscriber]] = [:]
        var dropped: [ObjectIdentifier: Int] = [:]
        var isFinished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Olayı o tipe abone olan herkese iletir. Abone yoksa hiçbir şey yapmaz.
    public func publish<Event: BusEvent>(_ event: Event) {
        let key = ObjectIdentifier(Event.self)
        let targets = state.withLock { state -> [Subscriber] in
            guard !state.isFinished, let subscribers = state.subscribers[key] else { return [] }
            return Array(subscribers.values)
        }
        guard !targets.isEmpty else { return }

        let dropped = targets.reduce(0) { count, subscriber in
            subscriber.yield(event) ? count : count + 1
        }
        if dropped > 0 {
            state.withLock { $0.dropped[key, default: 0] += dropped }
        }
    }

    /// `Event` tipindeki olaylar için yeni bir akış döndürür.
    /// - Parameter bufferLimit: Varsayılan `Event.bufferLimit`. En az 1.
    public func subscribe<Event: BusEvent>(
        to type: Event.Type = Event.self,
        bufferLimit: Int? = nil
    ) -> AsyncStream<Event> {
        let key = ObjectIdentifier(Event.self)
        let id = UUID()
        let limit = max(1, bufferLimit ?? Event.bufferLimit)
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(limit))

        let subscriber = Subscriber(
            yield: { event in
                guard let typed = event as? Event else { return true }
                switch continuation.yield(typed) {
                case .enqueued: return true
                case .dropped, .terminated: return false
                @unknown default: return true
                }
            },
            finish: { continuation.finish() }
        )

        let accepted = state.withLock { state -> Bool in
            guard !state.isFinished else { return false }
            state.subscribers[key, default: [:]][id] = subscriber
            return true
        }
        guard accepted else {
            continuation.finish()
            return stream
        }

        continuation.onTermination = { [weak self] _ in
            self?.removeSubscriber(key: key, id: id)
        }
        return stream
    }

    /// `Event` tipine o anda abone olan sayısı (teşhis ve testler için).
    public func subscriberCount<Event: BusEvent>(for type: Event.Type) -> Int {
        let key = ObjectIdentifier(Event.self)
        return state.withLock { $0.subscribers[key]?.count ?? 0 }
    }

    /// `Event` tipi için abonelerin tamponu dolduğu için düşen toplam olay sayısı.
    public func droppedEventCount<Event: BusEvent>(for type: Event.Type) -> Int {
        let key = ObjectIdentifier(Event.self)
        return state.withLock { $0.dropped[key] ?? 0 }
    }

    /// Tüm akışları bitirir; sonraki yayınlar yok sayılır, yeni abonelikler hemen biter.
    /// Uygulama kapanışında kullanılır.
    public func finishAll() {
        let all = state.withLock { state -> [Subscriber] in
            state.isFinished = true
            let all = state.subscribers.values.flatMap(\.values)
            state.subscribers.removeAll()
            return all
        }
        all.forEach { $0.finish() }
    }

    private func removeSubscriber(key: ObjectIdentifier, id: UUID) {
        state.withLock { state in
            state.subscribers[key]?[id] = nil
            if state.subscribers[key]?.isEmpty == true {
                state.subscribers[key] = nil
            }
        }
    }
}
