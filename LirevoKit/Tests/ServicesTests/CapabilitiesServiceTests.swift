// SPDX-License-Identifier: GPL-3.0-or-later

import Core
import CryptoKit
import Foundation
import os
import Testing
@testable import Services

/// M8-T3: `capabilities.json` — imza, son geçerli kopya, geri sarma, ETag, günlük kontrol. Ağ ve anahtar sahte.
struct CapabilitiesServiceTests {
    static let key = Curve25519.Signing.PrivateKey()
    static let url = URL(string: "https://example.com/capabilities.json")!

    /// Sahte sunucu: dosya, imza, ETag ve istek kaydı.
    final class Server: Sendable {
        struct State: Sendable {
            var json = Data()
            var signature = Data()
            var etag: String?
            var offline = false
            var requests: [URLRequest] = []
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        func publish(_ json: String, key: Curve25519.Signing.PrivateKey = CapabilitiesServiceTests.key, etag: String? = nil) {
            let data = Data(json.utf8)
            let signature = Data((try! key.signature(for: data)).base64EncodedString().utf8)
            state.withLock { $0.json = data; $0.signature = signature; $0.etag = etag }
        }

        var fetch: CapabilitiesService.Fetch {
            { request in
                try self.state.withLock { s in
                    s.requests.append(request)
                    if s.offline { throw URLError(.notConnectedToInternet) }
                    func response(_ code: Int) -> HTTPURLResponse {
                        HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: s.etag.map { ["ETag": $0] })!
                    }
                    if request.url!.pathExtension == "sig" { return (s.signature, response(200)) }
                    if let etag = s.etag, request.value(forHTTPHeaderField: "If-None-Match") == etag { return (Data(), response(304)) }
                    return (s.json, response(200))
                }
            }
        }

        var count: Int { state.withLock { $0.requests.count } }
    }

    final class Env {
        let directory = FileManager.default.temporaryDirectory.appending(path: "caps-\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: "caps-\(UUID().uuidString)")!
        let server = Server()
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        let flags = LiveFlags(FeatureFlags(enabled: [.lockScreenBridge, .lrclibProvider]))

        func service(flags: LiveFlags? = nil, bus: EventBus? = nil, configured: Bool = true) -> CapabilitiesService {
            let clock = clock
            return CapabilitiesService(
                configuration: configured ? CapabilitiesConfiguration(url: url, publicKey: key.publicKey.rawRepresentation) : nil,
                directory: directory, flags: flags ?? self.flags, osBuild: "26C62", appVersion: "1.0.0", defaults: defaults,
                eventBus: bus, fetch: server.fetch, now: { clock.withLock { $0 } })
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    static func json(issued: String = "2026-12-26T00:00:00Z", lockScreen: Bool = false, message: String = "null") -> String {
        #"{"schema":1,"issuedAt":"\#(issued)","features":{"lockScreenBridge":{"enabled":\#(lockScreen)}},"message":\#(message)}"#
    }

    @Test func validFileDisablesFeatureAndSurvivesRestart() async {
        let env = Env()
        env.server.publish(Self.json(message: #""  Known issue  ""#))
        let service = env.service()
        #expect(env.flags[.lockScreenBridge])
        await service.check()
        #expect(!env.flags[.lockScreenBridge] && env.flags[.lrclibProvider])
        #expect(await service.state.message == "Known issue")
        #expect(await service.health == .ok)

        // Yeniden açılış, ağ yok: saklı kopya kurulurken uygulanır.
        env.server.state.withLock { $0.offline = true }
        let flags = LiveFlags(FeatureFlags(enabled: [.lockScreenBridge]))
        let restarted = env.service(flags: flags)
        #expect(!flags[.lockScreenBridge])
        await restarted.check()
        #expect(!flags[.lockScreenBridge])
        #expect(await restarted.health == .ok)
    }

    /// Kabul ölçütü: imzası bozuk dosya reddedilir, son geçerli kopya sürer.
    @Test func badSignatureIsRejected() async {
        let env = Env()
        let service = env.service()
        env.server.publish(Self.json(), key: Curve25519.Signing.PrivateKey())        // başka anahtar
        await service.check()
        #expect(env.flags[.lockScreenBridge])
        #expect(await service.health == .degraded(reason: CapabilitiesService.HealthReason.invalidSignature))

        env.server.publish(Self.json())
        await service.check()
        #expect(!env.flags[.lockScreenBridge])
        #expect(await service.health == .ok)

        // İçerik imzadan sonra değiştirilmiş.
        env.server.state.withLock { $0.json = Data(Self.json(issued: "2027-01-01T00:00:00Z", lockScreen: true).utf8) }
        await service.check()
        #expect(!env.flags[.lockScreenBridge])

        for signature in ["", "not base64", Data(count: 64).base64EncodedString()] {
            env.server.state.withLock { $0.signature = Data(signature.utf8) }
            await service.check()
            #expect(!env.flags[.lockScreenBridge])
        }
    }

    /// Geçerli imzalı eski dosya kapatılmış özelliği geri açamaz; daha yenisi açabilir.
    @Test func olderFileCannotReenable() async {
        let env = Env()
        let service = env.service()
        env.server.publish(Self.json(issued: "2026-12-26T00:00:00Z"))
        await service.check()
        env.server.publish(Self.json(issued: "2026-12-01T00:00:00Z", lockScreen: true))
        await service.check()
        #expect(!env.flags[.lockScreenBridge])
        #expect(await service.health == .degraded(reason: CapabilitiesService.HealthReason.outdated))
        env.server.publish(#"{"schema":1}"#)                                       // tarihsiz
        await service.check()
        #expect(!env.flags[.lockScreenBridge])
        env.server.publish(Self.json(issued: "2026-12-27T00:00:00Z", lockScreen: true))
        await service.check()
        #expect(env.flags[.lockScreenBridge])
    }

    @Test func tamperedStoredCopyIsIgnored() async throws {
        let env = Env()
        env.server.publish(Self.json())
        await env.service().check()
        try Data(Self.json(lockScreen: true).utf8).write(to: env.directory.appending(path: "capabilities.json"))
        let flags = LiveFlags(FeatureFlags(enabled: [.lockScreenBridge]))
        let service = env.service(flags: flags)
        #expect(flags[.lockScreenBridge])                                          // kopya yok sayıldı: yerel varsayılan
        await service.check()
        #expect(!flags[.lockScreenBridge])
    }

    @Test func unsupportedOrBrokenContentIsRejected() async {
        let env = Env()
        let service = env.service()
        for body in [#"{"schema":2,"features":{"lockScreenBridge":{"enabled":false}}}"#, "bozuk"] {
            env.server.publish(body)
            await service.check()
            #expect(env.flags[.lockScreenBridge])
            #expect(await service.health == .degraded(reason: CapabilitiesService.HealthReason.invalidContent))
        }
    }

    @Test func etagAvoidsSecondDownload() async {
        let env = Env()
        env.server.publish(Self.json(), etag: "\"v1\"")
        let service = env.service()
        await service.check()
        #expect(env.server.count == 2)                                             // json + imza
        await service.check()
        #expect(env.server.count == 3)                                             // 304: imza istenmez
        #expect(await service.health == .ok && !env.flags[.lockScreenBridge])
    }

    @Test func checksOncePerDayAndRetriesAfterFailure() async {
        let env = Env()
        env.server.publish(Self.json())
        env.server.state.withLock { $0.offline = true }
        let service = env.service()
        #expect(await service.checkIfDue() == CapabilitiesService.retryInterval)
        #expect(env.server.count == 1)
        env.server.state.withLock { $0.offline = false }
        _ = await service.checkIfDue()
        #expect(env.server.count == 3)
        _ = await service.checkIfDue()
        #expect(env.server.count == 3)                                             // bugün yapıldı
        env.clock.withLock { $0 += 25 * 3600 }
        _ = await service.checkIfDue()
        #expect(env.server.count == 5)
        env.clock.withLock { $0 -= 72 * 3600 }                                     // saat geri alındı
        _ = await service.checkIfDue()
        #expect(env.server.count == 7)
    }

    @Test func unconfiguredMakesNoRequests() async {
        let env = Env()
        let service = env.service(configured: false)
        await service.start()
        await service.check()
        #expect(env.server.count == 0)
        #expect(await service.health == .disabled)
    }

    @Test func publishesUpdate() async {
        let env = Env(), bus = EventBus()
        var updates = bus.subscribe(to: CapabilitiesUpdated.self).makeAsyncIterator()
        env.server.publish(Self.json())
        await env.service(bus: bus).check()
        #expect(await updates.next()?.flags[.lockScreenBridge] == false)
    }

    @Test func configurationNeedsHTTPSAndKey() {
        let key = Self.key.publicKey.rawRepresentation.base64EncodedString()
        func make(_ url: String, _ key: String) -> CapabilitiesConfiguration? {
            CapabilitiesConfiguration(infoDictionary: [CapabilitiesConfiguration.urlInfoKey: url, CapabilitiesConfiguration.publicKeyInfoKey: key])
        }
        #expect(make("https://example.com/capabilities.json", key)?.signatureURL.absoluteString == "https://example.com/capabilities.json.sig")
        #expect(make("http://example.com/capabilities.json", key) == nil)
        #expect(make("", key) == nil && make("https://example.com/a", "") == nil && make("https://example.com/a", "AAAA") == nil)
    }

    @Test func messageIsTrimmedAndCapped() {
        #expect(CapabilitiesService.displayMessage("  ") == nil && CapabilitiesService.displayMessage(nil) == nil)
        #expect(CapabilitiesService.displayMessage(String(repeating: "a", count: 900))?.count == 300)
    }
}
