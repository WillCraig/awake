// swift-tools-version: 6.0
import PackageDescription

// One package for the whole product. M0 is the core and `awake serve`.
// M1 adds `awake-daemon` and the LaunchAgent plist. M2 adds the menu bar
// executable. SwiftUI stays in Sources/AwakeMenu behind `os(macOS)`.
// `awake install` is the only path that can call SMAppService.register().
let package = Package(
    name: "awake",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "awake", targets: ["awake"]),
        .executable(name: "awake-daemon", targets: ["awake-daemon"]),
        .executable(name: "AwakeMenuBar", targets: ["AwakeMenuBar"]),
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
                .linkedFramework("ServiceManagement", .when(platforms: [.macOS])),
            ]
        ),
        .executableTarget(
            name: "awake-daemon",
            dependencies: ["AwakeCore", "AwakeDaemon"],
            path: "Sources/AwakeDaemonMain"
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
        .target(name: "AwakeApp", dependencies: ["AwakeCore"]),
        .executableTarget(
            name: "AwakeMenuBar",
            dependencies: ["AwakeApp", "AwakeCore", "AwakeDaemon"],
            path: "Sources/AwakeMenu",
            exclude: ["Info.plist"],
            linkerSettings: [
                .linkedFramework("SwiftUI", .when(platforms: [.macOS])),
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .unsafeFlags(
                    [
                        "-Xlinker", "-sectcreate",
                        "-Xlinker", "__TEXT",
                        "-Xlinker", "__info_plist",
                        "-Xlinker", "Sources/AwakeMenu/Info.plist",
                    ],
                    .when(platforms: [.macOS])
                ),
            ]
        ),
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
        .testTarget(
            name: "AwakeAppTests",
            dependencies: ["AwakeApp", "AwakeCore"]
        ),
    ]
)
