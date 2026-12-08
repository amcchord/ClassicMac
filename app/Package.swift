// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ClassicMac",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        .executable(name: "ClassicMac", targets: ["ClassicMac"]),
        .executable(name: "ClassicMacNetHelper", targets: ["ClassicMacNetHelper"]),
        .library(name: "PlatinumKit", targets: ["PlatinumKit"])
    ],
    targets: [
        // The Platinum appearance (Mac OS 8/9) shared by every ClassicMac
        // front end: fonts, icons, pixel-exact controls and window chrome.
        // Platform-neutral SwiftUI/CoreGraphics, with the macOS window and
        // menu layer behind `#if os(macOS)`, so an iPad front end can reuse it.
        .target(
            name: "PlatinumKit",
            path: "Sources/PlatinumKit",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .target(
            name: "CMachineArchive",
            linkerSettings: [.linkedLibrary("z")]
        ),
        // Socket and shared-memory helpers for the guest display protocol.
        .target(
            name: "CDisplaySocket",
            path: "Sources/CDisplaySocket"
        ),
        // Thin C shim for vmnet shared-interface discovery.
        .target(
            name: "CVMNetInfo",
            path: "Sources/CVMNetInfo",
            linkerSettings: [.linkedFramework("vmnet")]
        ),
        // Bundled privileged helper bridging QEMU dgram sockets to macOS vmnet.
        .executableTarget(
            name: "ClassicMacNetHelper",
            path: "Sources/ClassicMacNetHelper",
            linkerSettings: [
                .linkedFramework("vmnet"),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "ClassicMac",
            dependencies: ["PlatinumKit", "CDisplaySocket", "CMachineArchive", "CVMNetInfo"],
            path: "Sources/ClassicMac",
            swiftSettings: [
                // The app predates Swift 6 strict concurrency; keep the v5
                // language mode until the concurrency audit is done.
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("vmnet"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .testTarget(
            name: "ClassicMacTests",
            dependencies: ["ClassicMac", "PlatinumKit"],
            path: "Tests/ClassicMacTests",
            resources: [.copy("Fixtures/Platinum")]
        )
    ]
)
