// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ProviderStubs",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .visionOS(.v2),
    ],
    products: [
        .library(name: "ProviderStubs", targets: ["ProviderStubs"]),
    ],
    dependencies: [
        .package(path: "../PrismCore"),
    ],
    targets: [
        .target(
            name: "ProviderStubs",
            dependencies: ["PrismCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
