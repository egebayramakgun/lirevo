// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

// Modül yapısı ve bağımlılık yönü: docs/trd.md §3.
// Alt modüller üsttekileri bilmez. Yeni üçüncü taraf bağımlılık eklenmez (izinli: GRDB, Sparkle).

let package = Package(
    name: "LirevoKit",
    defaultLocalization: "en",
    platforms: [.macOS("14.2")],
    products: [
        .library(
            name: "LirevoKit",
            targets: [
                "Core", "Persistence", "NowPlaying", "Lyrics", "Palette", "Analysis",
                "SceneEngine", "Rendering", "Presentation", "Platform", "Language", "Services", "LockScreenBridge",
            ]
        ),
    ],
    dependencies: [
        // İzinli üçüncü taraf bağımlılık (CLAUDE.md): SQLite erişimi, docs/trd.md §1.
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.0"),
    ],
    targets: [
        .target(name: "CAtomics"),
        .target(name: "Core"),
        .target(name: "Persistence", dependencies: ["Core", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "NowPlaying", dependencies: ["Core"]),
        .target(name: "Platform", dependencies: ["Core"]),
        .target(name: "Services", dependencies: ["Core"]),
        .target(name: "Analysis", dependencies: ["Core", "CAtomics"]),
        .target(name: "Palette", dependencies: ["Core", "Persistence"]),
        .target(name: "Lyrics", dependencies: ["Core", "Persistence"]),
        .target(name: "Language", dependencies: ["Core", "Persistence", "Lyrics"], resources: [.copy("Resources/symbol-seed.json")]),
        .target(name: "SceneEngine", dependencies: ["Core", "NowPlaying", "Lyrics", "Palette", "Analysis"]),
        .target(name: "Rendering", dependencies: ["Core", "SceneEngine", "Language", "Lyrics"]),
        .target(name: "Presentation", dependencies: ["Core", "SceneEngine", "Rendering", "Platform"]),
        // Private API (SkyLight) yalnız bu hedefte, dlopen/dlsym ile (CLAUDE.md; docs/trd.md §4.7). M9.
        .target(name: "LockScreenBridge", dependencies: ["Core"]),

        .testTarget(name: "CoreTests", dependencies: ["Core"]),
        .testTarget(name: "ServicesTests", dependencies: ["Services", "Core"]),
        .testTarget(name: "CAtomicsTests", dependencies: ["CAtomics"]),
        .testTarget(name: "NowPlayingTests", dependencies: ["NowPlaying", "Core"]),
        .testTarget(name: "PaletteTests", dependencies: ["Palette", "Core", "Persistence"]),
        .testTarget(name: "AnalysisTests", dependencies: ["Analysis", "Core"]),
        .testTarget(name: "PresentationTests", dependencies: ["Presentation", "Core"]),
        .testTarget(name: "RenderingTests", dependencies: ["Rendering", "SceneEngine", "Lyrics"], exclude: ["Snapshots"]),
        .testTarget(name: "SceneEngineTests", dependencies: ["SceneEngine", "Analysis", "Lyrics", "Palette", "Core"]),
        .testTarget(name: "PlatformTests", dependencies: ["Platform", "Core"]),
        .testTarget(name: "LockScreenBridgeTests", dependencies: ["LockScreenBridge", "Core"]),
        .testTarget(name: "LyricsTests", dependencies: ["Lyrics", "Core", "Persistence"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LanguageTests", dependencies: ["Language", "Lyrics", "Core", "Persistence"]),
        .testTarget(name: "PersistenceTests", dependencies: ["Persistence", "Core", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "PackageStructureTests", dependencies: [
            "Core", "Persistence", "NowPlaying", "Lyrics", "Palette", "Analysis",
            "SceneEngine", "Rendering", "Presentation", "Platform", "Language", "Services", "LockScreenBridge",
        ]),
    ],
    swiftLanguageModes: [.v6]
)
