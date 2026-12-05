// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SnapchatNotify",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "SnapCore", targets: ["SnapCore"]),
        .executable(name: "SnapchatNotify", targets: ["SnapchatNotify"])
    ],
    dependencies: [
        // Pinned exactly; Package.resolved records the revision. Only the app target links Sparkle.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "SnapCore", dependencies: ["CSQLite"]),
        .executableTarget(
            name: "SnapchatNotify",
            dependencies: ["SnapCore", .product(name: "Sparkle", package: "Sparkle")],
            // The app bundle keeps Sparkle.framework in Contents/Frameworks (see build-app.sh).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "SnapCoreTests", dependencies: ["SnapCore", "CSQLite"])
    ]
)
