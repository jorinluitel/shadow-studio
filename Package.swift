// swift-tools-version: 6.0
// ShadowStudio — Milestone 1: Loop Player & Recorder.
// Open this file in Xcode (File ▸ Open…) to get a full project, or build from
// the terminal with `swift build` / `scripts/build-app.sh`.
import PackageDescription
import Foundation

// Absolute path to the package root, so the linker can embed Info.plist no
// matter which directory Xcode or SwiftPM runs it from.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
    name: "ShadowStudio",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .executable(name: "ShadowStudio", targets: ["ShadowStudio"]),
        .executable(name: "SlicerCheck", targets: ["SlicerCheck"]),
        .library(name: "StudioCore", targets: ["StudioCore"]),
    ],
    dependencies: [
        // On-device speech recognition with word timestamps (Milestone 2).
        // Models download once to Application Support; everything after that
        // runs offline.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.1.1"),
    ],
    targets: [
        // Models + Services. Platform-neutral (AVFoundation, Accelerate,
        // WhisperKit).
        .target(
            name: "StudioCore",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ],
            path: "Sources/StudioCore"
        ),
        // SwiftUI app: ViewModels + Views.
        .executableTarget(
            name: "ShadowStudio",
            dependencies: ["StudioCore"],
            path: "Sources/ShadowStudio",
            linkerSettings: [
                // Embeds Info.plist (NSMicrophoneUsageDescription) into the
                // binary so macOS can show the mic prompt even when the binary
                // is run straight from Xcode / `swift run` without a bundle.
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "\(packageRoot)/Support/Info.plist",
                ], .when(platforms: [.macOS])),
            ]
        ),
        // Command-line verification: synthesises a speech-like WAV, slices
        // it and checks the cut points. `swift run SlicerCheck`
        .executableTarget(
            name: "SlicerCheck",
            dependencies: ["StudioCore"],
            path: "Sources/SlicerCheck"
        ),
        .testTarget(
            name: "StudioCoreTests",
            dependencies: ["StudioCore"],
            path: "Tests/StudioCoreTests"
        ),
    ]
)
