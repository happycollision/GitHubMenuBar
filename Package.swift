// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Lockkeeper",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        // Snapshot testing for visual regression tests
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", from: "1.17.0")
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .executableTarget(
            name: "Lockkeeper",
            resources: [
                .process("Assets.xcassets")
            ]
        ),
        .testTarget(
            name: "LockkeeperTests",
            dependencies: [
                "Lockkeeper",
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing")
            ]
        )
    ]
)
