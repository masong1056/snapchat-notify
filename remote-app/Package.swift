// swift-tools-version: 5.9
import PackageDescription

// Snapchat Notify Remote for macOS: a SwiftUI shell around the Go listener core in ../remote-client.
// It is a separate package so the Snapchat Notify (server) app's build and release path are untouched.
let package = Package(
    name: "SnapchatNotifyRemote",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
        .executable(name: "SnapchatNotifyRemote", targets: ["SnapchatNotifyRemote"])
    ],
    dependencies: [
        // Same pinned Sparkle as the server app. Only the app target links it.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        // Shared colour palette only.
        .package(path: "../app")
    ],
    targets: [
        .target(name: "RemoteCore"),
        .executableTarget(
            name: "SnapchatNotifyRemote",
            dependencies: [
                "RemoteCore",
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "SnapCore", package: "app")
            ],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"])
    ]
)
