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
        ),
        // Text recognition for photos. Linked by the Yap app only: it imports Vision, which
        // the keyboard and Live Activity extensions must not carry.
        .library(
            name: "YapVision",
            targets: ["YapVision"]
        )
    ],
    targets: [
        .target(
            name: "YapCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "YapVision",
            dependencies: ["YapCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "YapCoreTests",
            dependencies: ["YapCore", "YapVision"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
