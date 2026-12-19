// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import Core

@Suite struct FeatureFlagsTests {
    private let osBuild = "25B78"
    private let appVersion = "1.0.0"

    private func json(_ string: String) -> Data { Data(string.utf8) }

    @Test func defaultsEnableOnlyShippedFeatures() {
        let flags = FeatureFlags.default
        #expect(flags[.lrclibProvider])
        #expect(flags[.symbolMapperML])
        #expect(flags[.lockScreenBridge])                 // M9-T5: deneysel, kullanıcı ayrıca açar
        #expect(!flags[.translation])
        #expect(!flags[.clipExport])
    }

    @Test func remoteCanDisable() {
        let remote = RemoteCapabilities(features: ["lrclibProvider": .init(enabled: false)])
        let flags = FeatureFlags.default.applying(remote, osBuild: osBuild, appVersion: appVersion)
        #expect(!flags[.lrclibProvider])
        #expect(flags[.symbolMapperML])
    }

    @Test func remoteCannotEnable() {
        let remote = RemoteCapabilities(features: ["clipExport": .init(enabled: true)])
        let flags = FeatureFlags.default.applying(remote, osBuild: osBuild, appVersion: appVersion)
        #expect(!flags[.clipExport])
    }

    @Test func blockedOSBuildDisables() {
        let local = FeatureFlags(enabled: [.lockScreenBridge])
        let remote = RemoteCapabilities(features: ["lockScreenBridge": .init(blockedOSBuilds: ["25C5048a", osBuild])])
        #expect(!local.applying(remote, osBuild: osBuild, appVersion: appVersion)[.lockScreenBridge])
        #expect(local.applying(remote, osBuild: "25A1", appVersion: appVersion)[.lockScreenBridge])
    }

    @Test func blockedAppVersionDisables() {
        let remote = RemoteCapabilities(features: ["lrclibProvider": .init(blockedAppVersions: ["1.0.0"])])
        #expect(!FeatureFlags.default.applying(remote, osBuild: osBuild, appVersion: "1.0.0")[.lrclibProvider])
        #expect(FeatureFlags.default.applying(remote, osBuild: osBuild, appVersion: "1.0.1")[.lrclibProvider])
    }

    @Test func decodesTheDocumentedExample() throws {
        // docs/backend_schema.md §8.2
        let data = json("""
        {
          "schema": 1,
          "issuedAt": "2026-11-07T00:00:00Z",
          "minAppVersion": "1.0.0",
          "features": {
            "lockScreenBridge": { "enabled": true, "blockedOSBuilds": ["25C5048a"], "blockedAppVersions": [] },
            "lrclibProvider": { "enabled": true },
            "translation": { "enabled": true },
            "clipExport": { "enabled": true }
          },
          "message": null
        }
        """)
        let remote = try RemoteCapabilities.decode(from: data)
        #expect(remote.schema == 1)
        #expect(remote.issuedAt != nil)
        #expect(remote.features["lockScreenBridge"]?.blockedOSBuilds == ["25C5048a"])
        #expect(remote.message == nil)
        #expect(FeatureFlags.default.applying(remote, osBuild: osBuild, appVersion: appVersion) == .default)
    }

    @Test func ignoresUnknownFeaturesAndKeys() {
        let data = json("""
        { "schema": 1, "future": 42, "features": { "holograms": { "enabled": false }, "translation": { "colour": "x" } } }
        """)
        let flags = FeatureFlags.default.applying(remoteData: data, osBuild: osBuild, appVersion: appVersion)
        #expect(flags == .default)
    }

    @Test func missingEnabledMeansAllowed() throws {
        let remote = try RemoteCapabilities.decode(from: json(#"{ "schema": 1, "features": { "lrclibProvider": {} } }"#))
        #expect(remote.features["lrclibProvider"]?.enabled == true)
    }

    @Test func failsSafeOnMissingOrMalformedData() {
        let local = FeatureFlags.default
        #expect(local.applying(remoteData: nil, osBuild: osBuild, appVersion: appVersion) == local)
        #expect(local.applying(remoteData: json("not json"), osBuild: osBuild, appVersion: appVersion) == local)
        #expect(local.applying(remoteData: json(#"{ "features": {} }"#), osBuild: osBuild, appVersion: appVersion) == local)
    }

    @Test func ignoresNewerSchema() {
        let data = json(#"{ "schema": 2, "features": { "lrclibProvider": { "enabled": false } } }"#)
        let flags = FeatureFlags.default.applying(remoteData: data, osBuild: osBuild, appVersion: appVersion)
        #expect(flags[.lrclibProvider])
    }

    @Test func flagNamesMatchCapabilitiesKeys() {
        #expect(Set(FeatureFlag.allCases.map(\.rawValue)) ==
                ["lockScreenBridge", "lrclibProvider", "translation", "clipExport", "symbolMapperML"])
    }

    @Test func readsOSBuild() {
        #expect(!SystemInfo.osBuild.isEmpty)
    }
}
