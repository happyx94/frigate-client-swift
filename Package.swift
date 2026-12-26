// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "frigate-client-swift",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16), .watchOS(.v9), .visionOS(.v1)],
    products: [
        .library(name: "FrigateKit", targets: ["FrigateKit"]),
    ],
    targets: [
        .target(name: "FrigateKit"),
        .testTarget(name: "FrigateKitTests", dependencies: ["FrigateKit"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
