// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ProviderGFN",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "ProviderGFN", targets: ["ProviderGFN"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
        .package(path: "../PrismMedia"),
        .package(url: "https://github.com/livekit/webrtc-xcframework.git", exact: "150.7871.10"),
    ],
    targets: [
        .target(
            name: "ProviderGFN",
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
            name: "ProviderGFNTests",
            dependencies: ["ProviderGFN", "PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
