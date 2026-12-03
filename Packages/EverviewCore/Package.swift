// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EverviewCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EverviewCore", targets: ["EverviewCore"]),
    ],
    targets: [
        .target(name: "EverviewCore"),
        .testTarget(name: "EverviewCoreTests", dependencies: ["EverviewCore"]),
    ]
)
