// swift-tools-version: 5.10
import PackageDescription

let strictConcurrency: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "CadenceCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "CadenceCore",
            targets: ["CadenceCore"]
        ),
    ],
    targets: [
        .target(
            name: "CadenceCore",
            path: "Sources/CadenceCore",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "CadenceCoreTests",
            dependencies: ["CadenceCore"],
            path: "Tests/CadenceCoreTests",
            swiftSettings: strictConcurrency
        ),
    ]
)
