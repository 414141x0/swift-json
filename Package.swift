// swift-tools-version: 6.4

import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6), .strictMemorySafety(), .enableUpcomingFeature("InternalImportsByDefault"), .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableExperimentalFeature("Lifetimes"),
]

let package = Package(
    name: "swift-json",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [.library(name: "JSON", targets: ["JSON"])],
    dependencies: [.package(url: "https://github.com/414141x0/swift-simd.git", .upToNextMinor(from: "0.6.0"))],
    targets: [
        .target(name: "JSON", dependencies: [.product(name: "SIMDKit", package: "swift-simd")], swiftSettings: settings),
        .testTarget(name: "JSONTests", dependencies: ["JSON"], swiftSettings: settings),
    ]
)
