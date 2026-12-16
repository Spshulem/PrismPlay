// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ProviderBoosteroid",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "ProviderBoosteroid", targets: ["ProviderBoosteroid"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
        .package(path: "../PrismMedia"),
        .package(url: "https://github.com/livekit/webrtc-xcframework.git", exact: "150.7871.10"),
    ],
    targets: [
        .target(
            name: "ProviderBoosteroid",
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
            name: "ProviderBoosteroidTests",
            dependencies: ["ProviderBoosteroid", "PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
