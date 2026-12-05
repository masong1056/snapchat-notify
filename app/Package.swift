// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SnapchatNotify",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "SnapCore", targets: ["SnapCore"]),
        .executable(name: "SnapchatNotify", targets: ["SnapchatNotify"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "SnapCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "SnapchatNotify", dependencies: ["SnapCore"]),
        .testTarget(name: "SnapCoreTests", dependencies: ["SnapCore", "CSQLite"])
    ]
)
