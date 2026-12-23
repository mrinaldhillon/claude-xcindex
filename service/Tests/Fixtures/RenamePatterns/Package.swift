// swift-tools-version: 6.0
import PackageDescription

// Every way Swift writes a name that a rename has to follow, or leave alone.
// RenamePatternsTests renames each symbol declared here, all at once, and
// builds the result. docs/rename-patterns.md lists the patterns.
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]
let package = Package(
    name: "RenamePatterns",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CBridge"),
        .target(name: "Kit", swiftSettings: settings),
        .target(name: "App", dependencies: ["Kit", "CBridge"], swiftSettings: settings),
        .testTarget(name: "AppTests", dependencies: ["App", "Kit"], swiftSettings: settings)
    ]
)
