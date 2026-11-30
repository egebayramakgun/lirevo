// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

// Söz isabet ve zamanlama ölçüm aracı (docs/trd.md "Test korpusu", docs/implementation_plan.md M5-T5).
// Uygulamanın gerçek sağlayıcılarını (LirevoKit) korpusa karşı çalıştırır.
let package = Package(
    name: "LirevoBench",
    platforms: [.macOS("14.2")],
    dependencies: [.package(path: "../../LirevoKit")],
    targets: [
        .executableTarget(name: "LirevoBench", dependencies: [.product(name: "LirevoKit", package: "LirevoKit")]),
    ],
    swiftLanguageModes: [.v6]
)
