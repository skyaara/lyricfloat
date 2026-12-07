// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LyricFloat",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "LyricFloat",
            path: "Sources/LyricFloat",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // `swift test` — logic tests; nothing here needs Spotify, the network or permissions.
        .testTarget(
            name: "LyricFloatTests",
            dependencies: ["LyricFloat"],
            path: "Tests/LyricFloatTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
