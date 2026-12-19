// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YapCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "YapCore",
            targets: ["YapCore"]
        )
    ],
    targets: [
        .target(
            name: "YapCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "YapCoreTests",
            dependencies: ["YapCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
