// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "QuickSHA",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "QuickSHACore", targets: ["QuickSHACore"]),
        .executable(name: "QuickSHA", targets: ["QuickSHA"])
    ],
    targets: [
        .target(name: "QuickSHACore"),
        .executableTarget(name: "QuickSHA", dependencies: ["QuickSHACore"]),
        .testTarget(name: "QuickSHACoreTests", dependencies: ["QuickSHACore"])
    ]
)
