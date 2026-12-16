// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PrismMedia",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "PrismMedia", targets: ["PrismMedia"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
        .package(url: "https://github.com/livekit/webrtc-xcframework.git", exact: "150.7871.10"),
    ],
    targets: [
        .target(
            name: "PrismMedia",
            dependencies: [
                "PrismCore",
                .product(name: "LiveKitWebRTC", package: "webrtc-xcframework"),
            ],
            resources: [
                .copy("Shaders/PrismShaders.metal"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "PrismMediaTests",
            dependencies: ["PrismMedia", "PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
