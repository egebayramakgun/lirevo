// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

// M0 spike'ları (docs/implementation_plan.md M0). Ana projeden bağımsızdır; buradaki kod
// ana projeye kopyalanmaz, yalnız öğrenilen sonuç docs/spikes/S<n>.md'ye yazılır.
// Derleme ve paketleme: Spikes/bundle.sh <ÜrünAdı>

let package = Package(
    name: "Spikes",
    platforms: [.macOS("14.2")],
    dependencies: [
        // Yalnız NowPlayingProbe için: uygulamanın kendi modülleri gerçek oynatıcıyla sınanır.
        .package(path: "../LirevoKit"),
    ],
    targets: [
        .target(name: "SpikeAtomics"),
        .target(name: "SpikeSupport"),
        .executableTarget(name: "S1AudioTap", dependencies: ["SpikeSupport", "SpikeAtomics"]),
        .executableTarget(name: "S2NowPlaying", dependencies: ["SpikeSupport"]),
        .executableTarget(name: "NowPlayingProbe", dependencies: ["SpikeSupport", .product(name: "LirevoKit", package: "LirevoKit")]),
        .executableTarget(name: "S3LRCLIB", dependencies: ["SpikeSupport"]),
        // .metal dosyaları swift build ile derlenmez; bundle.sh Metal Toolchain ile default.metallib üretir.
        .executableTarget(name: "S4Capture", dependencies: ["SpikeSupport", "SpikeAtomics"]),
        .executableTarget(name: "S4Align", dependencies: ["SpikeSupport"]),
        .executableTarget(name: "S5LockScreen", dependencies: ["SpikeSupport"]),
        .executableTarget(name: "S6Fisheye", dependencies: ["SpikeSupport"], exclude: ["Shaders"]),
    ],
    swiftLanguageModes: [.v6]
)
