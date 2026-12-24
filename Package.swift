// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Spatially",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
        .watchOS(.v10)
    ],
    products: [
        .library(
            name: "SpatiallyCore",
            targets: ["SpatiallyCore"]
        )
    ],
    targets: [
        .target(
            name: "SpatiallyCore",
            path: "Sources/SpatiallyCore"
        ),
        .testTarget(
            name: "SpatiallyCoreTests",
            dependencies: ["SpatiallyCore"],
            path: "Tests/SpatiallyCoreTests"
        )
    ]
)
