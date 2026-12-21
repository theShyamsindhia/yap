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
        ),
        // Yap's own resource usage: the samples, the store and the upload to a paired Mac.
        // Linked by the Yap app only. The keyboard, the Live Activity and the Lock Screen
        // camera never sample or upload, and carry none of this.
        .library(
            name: "YapTelemetry",
            targets: ["YapTelemetry"]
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
        .target(
            name: "YapTelemetry",
            dependencies: ["YapCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "YapCoreTests",
            dependencies: ["YapCore", "YapVision", "YapTelemetry"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
