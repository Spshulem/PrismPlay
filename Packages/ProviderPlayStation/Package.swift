// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ProviderPlayStation",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "ProviderPlayStation", targets: ["ProviderPlayStation"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
        .package(path: "../PrismMedia"),
    ],
    targets: [
        .target(
            name: "ProviderPlayStation",
            dependencies: [
                "PrismCore",
                "PrismMedia",
            ],
            resources: [
                .process("Resources"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "ProviderPlayStationTests",
            dependencies: ["ProviderPlayStation", "PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
