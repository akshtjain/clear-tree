// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClearTree",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ClearTreeCore", targets: ["ClearTreeCore"]),
        .executable(name: "cleartree", targets: ["cleartree"]),
        .executable(name: "ClearTreeApp", targets: ["ClearTreeApp"]),
    ],
    targets: [
        .target(name: "ClearTreeCore"),
        .executableTarget(name: "cleartree", dependencies: ["ClearTreeCore"]),
        .executableTarget(name: "ClearTreeApp", dependencies: ["ClearTreeCore"]),
        .testTarget(name: "ClearTreeCoreTests", dependencies: ["ClearTreeCore"]),
    ]
)
