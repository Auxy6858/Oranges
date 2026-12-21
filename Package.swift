// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Oranges",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "OrangesCore",
            targets: ["OrangesCore"]
        ),
        .executable(
            name: "oranges",
            targets: ["oranges"]
        ),
    ],
    dependencies: [
        .package(
            url: "https://github.com/apple/swift-argument-parser.git",
            from: "1.3.0"
        ),
    ],
    targets: [
        .target(
            name: "OrangesCore"
        ),
        .executableTarget(
            name: "oranges",
            dependencies: [
                "OrangesCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "OrangesCoreTests",
            dependencies: ["OrangesCore"]
        ),
    ]
)
