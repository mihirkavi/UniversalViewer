// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UniversalViewer",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ViewerCore", targets: ["ViewerCore"]),
        .executable(name: "UniversalViewer", targets: ["UniversalViewer"]),
        .executable(name: "uview", targets: ["uview"]),
    ],
    targets: [
        .target(name: "ViewerCore"),
        .executableTarget(name: "UniversalViewer", dependencies: ["ViewerCore"]),
        .executableTarget(name: "uview", dependencies: ["ViewerCore"]),
        .testTarget(name: "ViewerCoreTests", dependencies: ["ViewerCore"]),
    ]
)
