// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ProviderMoonlight",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
        .tvOS(.v18),
    ],
    products: [
        .library(name: "ProviderMoonlight", targets: ["ProviderMoonlight"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
        .package(path: "../PrismMedia"),
    ],
    targets: [
        .target(
            name: "ProviderMoonlight",
            dependencies: [
                "PrismCore",
                "PrismMedia",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "ProviderMoonlightTests",
            dependencies: ["ProviderMoonlight", "PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
