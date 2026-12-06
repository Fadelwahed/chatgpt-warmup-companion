// swift-tools-version: 6.2
// Warm-up menu-bar companion. AppKit, SwiftUI and Foundation, plus one dependency for the command line
// tool: apple/swift-argument-parser (Apache-2.0; see NOTICE.md and LICENSES/).
// App shell adapted from Nameplate (MIT, Peter Steinberger); see NOTICE.md.

import PackageDescription

let package = Package(
    name: "WarmupMenu",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(name: "WarmupMenu", targets: ["WarmupMenu"]),
        // The command's name is written here as a literal: the manifest is read before any target is
        // built, so it cannot use `CommandName.binary`. A test checks that the two agree.
        .executable(name: "warmctl", targets: ["WarmupCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2")
    ],
    targets: [
        .target(name: "WarmupCore", resources: [.process("Resources/Localizable.xcstrings")]),
        .executableTarget(name: "WarmupMenu", dependencies: ["WarmupCore"]),
        .executableTarget(
            name: "WarmupCLI",
            dependencies: ["WarmupCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
        .testTarget(
            name: "WarmupCoreTests", dependencies: ["WarmupCore", "WarmupCLI"],
            exclude: ["CLIExamples", "Fixtures"]),
    ])
