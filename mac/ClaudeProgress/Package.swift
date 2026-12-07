// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClaudeProgress",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "ClaudeProgress", targets: ["ClaudeProgressApp"])
    ],
    targets: [
        .target(
            name: "ProgressCore",
            path: "Sources/ProgressCore"
        ),
        .executableTarget(
            name: "ClaudeProgressApp",
            dependencies: ["ProgressCore"],
            path: "Sources/ClaudeProgressApp"
        ),
        .testTarget(
            name: "ProgressCoreTests",
            dependencies: ["ProgressCore"],
            path: "Tests/ProgressCoreTests"
        )
    ]
)
