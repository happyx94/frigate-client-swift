// swift-tools-version: 6.0
// Example programs built on FrigateKit. This is its own package so the library keeps no extra targets.
//
//   swift run --package-path Examples alerts-to-ntfy
//   swift run --package-path Examples save-alert-clips ./clips
import PackageDescription

let package = Package(
    name: "frigate-examples",
    platforms: [.macOS(.v13)],
    dependencies: [
        // Copy this line into your own package to use FrigateKit.
        .package(url: "https://github.com/happyx94/frigate-client-swift", from: "0.8.2")
    ],
    targets: [
        .target(
            name: "AlertExamples",
            dependencies: [.product(name: "FrigateKit", package: "frigate-client-swift")]),
        .executableTarget(name: "alerts-to-ntfy", dependencies: ["AlertExamples"]),
        .executableTarget(name: "save-alert-clips", dependencies: ["AlertExamples"]),
        .testTarget(name: "AlertExamplesTests", dependencies: ["AlertExamples"]),
    ],
    swiftLanguageModes: [.v6]
)
