// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ProviderXbox",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "ProviderXbox", targets: ["ProviderXbox"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
        .package(path: "../PrismMedia"),
        .package(url: "https://github.com/livekit/webrtc-xcframework.git", exact: "150.7871.10"),
    ],
    targets: [
        .target(
            name: "ProviderXbox",
            dependencies: [
                "PrismCore",
                "PrismMedia",
                .product(name: "LiveKitWebRTC", package: "webrtc-xcframework"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "ProviderXboxTests",
            dependencies: ["ProviderXbox", "PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
