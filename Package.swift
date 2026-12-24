// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CameraDuo",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .watchOS(.v10)
    ],
    products: [
        .library(
            name: "CameraDuoCore",
            targets: ["CameraDuoCore"]
        )
    ],
    targets: [
        .target(
            name: "CameraDuoCore",
            path: "Sources/CameraDuoCore"
        ),
        .testTarget(
            name: "CameraDuoCoreTests",
            dependencies: ["CameraDuoCore"],
            path: "Tests/CameraDuoCoreTests"
        )
    ]
)
