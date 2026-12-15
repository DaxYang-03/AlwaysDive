// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AlwaysDive",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(
            name: "AlwaysDiveCore",
            targets: ["AlwaysDiveCore"]
        ),
        .executable(
            name: "AlwaysDiveApp",
            targets: ["AlwaysDiveApp"]
        ),
        .executable(
            name: "AlwaysDiveCLI",
            targets: ["AlwaysDiveCLI"]
        ),
        .executable(
            name: "MockSkydiveApp",
            targets: ["MockSkydiveApp"]
        ),
    ],
    targets: [
        .target(
            name: "AlwaysDiveCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "AlwaysDiveApp",
            dependencies: ["AlwaysDiveCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("Security"),
                .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "AlwaysDiveCLI",
            dependencies: ["AlwaysDiveCore"]
        ),
        .executableTarget(
            name: "MockSkydiveApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(
            name: "AlwaysDiveCoreTests",
            dependencies: ["AlwaysDiveCore"]
        ),
        .testTarget(
            name: "AlwaysDiveAppTests",
            dependencies: ["AlwaysDiveApp"]
        ),
    ]
)
