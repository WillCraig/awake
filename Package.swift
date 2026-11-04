// swift-tools-version: 6.0
import PackageDescription

// One package for the whole product. M0 fills AwakeCore, the assertion
// backend, the foreground server, and the `awake` executable. AwakeMCP and
// AwakeApp compile as placeholders so M2 and M3 can land in their own PRs
// without rearranging the package. The menu bar target stays free of AppKit
// until M2: this package has to build on Linux.
let package = Package(
    name: "awake",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "awake", targets: ["awake"]),
        .library(name: "AwakeCore", targets: ["AwakeCore"]),
        .library(name: "AwakeAssertions", targets: ["AwakeAssertions"]),
        .library(name: "AwakeDaemon", targets: ["AwakeDaemon"]),
        .library(name: "AwakeMCP", targets: ["AwakeMCP"]),
        .library(name: "AwakeApp", targets: ["AwakeApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.5.0"),
    ],
    targets: [
        .target(
            name: "CPlatform",
            linkerSettings: [
                .linkedLibrary("proc", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "AwakeCore",
            dependencies: ["CPlatform"]
        ),
        .target(
            name: "AwakeAssertions",
            dependencies: ["AwakeCore"],
            linkerSettings: [
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
                .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "AwakeDaemon",
            dependencies: ["AwakeCore", "AwakeAssertions", "CPlatform"],
            linkerSettings: [
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(
            name: "awake",
            dependencies: [
                "AwakeCore",
                "AwakeDaemon",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/AwakeCLI"
        ),
        .target(
            name: "AwakeMCP",
            dependencies: ["AwakeCore"]
        ),
        .target(name: "AwakeApp"),
        .testTarget(
            name: "AwakeCoreTests",
            dependencies: ["AwakeCore"]
        ),
        .testTarget(
            name: "AwakeDaemonTests",
            dependencies: ["AwakeDaemon", "AwakeCore"]
        ),
        .testTarget(
            name: "AwakeCLITests",
            dependencies: ["awake", "AwakeCore"]
        ),
    ]
)
