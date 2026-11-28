// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AISecretary",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "AISecretary", targets: ["AISecretary"]),
               .executable(name: "MediaBenchmark", targets: ["MediaBenchmark"])],
    dependencies: [
        .package(url: "https://github.com/tmandry/AXSwift.git", revision: "e18a18453d135ad45809a384ee5139e05ea52def"),
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.19.0")
    ],
    targets: [
        .target(name: "CopilotCore", path: "AISecretary/Window", exclude: ["FloatingPanel.swift"]),
        .target(name: "CopilotRuntime", dependencies: ["CopilotCore", "AXSwift", .product(name: "SQLCipher", package: "SQLCipher.swift")], path: "AISecretary", exclude: ["Window/PanelPlacement.swift", "Window/PanelSizePolicy.swift", "Window/FollowPolicy.swift", "App/main.swift"], swiftSettings: [.unsafeFlags(["-Xcc", "-DSQLITE_HAS_CODEC"]) ]),
        .executableTarget(name: "AISecretary", dependencies: ["CopilotRuntime"], path: "AISecretary/App", exclude: ["AppDelegate.swift", "CopilotModel.swift", "SecretaryView.swift", "AISettingsView.swift", "InlineMessageListView.swift", "ChatCalibrationView.swift", "SessionResolutionView.swift", "MediaSampleView.swift"], sources: ["main.swift"]),
        .executableTarget(name: "MediaBenchmark", dependencies: ["CopilotRuntime"], path: "Tools/MediaBenchmark", exclude: ["classify.sh", "download-assets.sh", "prepare-runtime.sh", "model-manifest.json"], sources: ["main.swift", "evaluate.swift"]),
        .testTarget(name: "CopilotCoreTests", dependencies: ["CopilotCore"], path: "Tests/CopilotCoreTests"),
        .testTarget(name: "CopilotRuntimeTests", dependencies: ["CopilotRuntime"], path: "Tests/CopilotRuntimeTests")
    ]
)
