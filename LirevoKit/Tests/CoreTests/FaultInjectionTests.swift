// SPDX-License-Identifier: GPL-3.0-or-later

import Testing
@testable import Core

/// M8-T2: hata enjeksiyonu anahtarları — ortam değişkeni ayrıştırma ve görev yerel geçersiz kılma.
struct FaultInjectionTests {
    @Test func parsesEnvironmentValue() {
        #expect(FaultInjection.parse(nil).isEmpty && FaultInjection.parse("").isEmpty)
        #expect(FaultInjection.parse("noMetal, noNetwork,bogus") == [.noMetal, .noNetwork])
        #expect(FaultInjection.parse("all") == Set(Fault.allCases))
    }

    @Test func taskLocalOverride() async {
        #expect(!FaultInjection.isActive(.badDatabase))
        FaultInjection.$override.withValue([.badDatabase]) {
            #expect(FaultInjection.isActive(.badDatabase) && !FaultInjection.isActive(.noMetal))
        }
        await FaultInjection.$override.withValue([.noMetal]) {
            let inherited = await Task { FaultInjection.isActive(.noMetal) }.value
            #expect(inherited)
        }
        #expect(!FaultInjection.isActive(.noMetal))
    }
}
