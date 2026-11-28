// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FluenceKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "FluenceExtensions", targets: ["FluenceExtensions"]),
        .library(name: "FluenceApps", targets: ["FluenceApps"]),
        // SwiftData models shared by the launcher, its XPC services and a future iOS companion.
        .library(name: "FluenceData", targets: ["FluenceData"]),
        // The XPC interfaces between the launcher and its background services.
        .library(name: "FluenceXPC", targets: ["FluenceXPC"]),
        // Pure logic behind the built-in tools.
        .library(name: "FluenceTools", targets: ["FluenceTools"]),
        // Chat clients for Anthropic and OpenAI-compatible servers (including local ones), plus Keychain storage.
        .library(name: "FluenceAI", targets: ["FluenceAI"]),
        // A small real-time audio relay (C) used by the Audio Matrix dock widget.
        .library(name: "AudioRelay", targets: ["AudioRelay"]),
        // Folder Rules: the rule model, condition checks, name templates and safety rules. Pure logic, no file changes.
        .library(name: "FluenceFiles", targets: ["FluenceFiles"]),
    ],
    targets: [
        .target(name: "FluenceExtensions"),
        .testTarget(name: "FluenceExtensionsTests", dependencies: ["FluenceExtensions"]),
        .target(name: "FluenceApps"),
        .testTarget(name: "FluenceAppsTests", dependencies: ["FluenceApps"]),
        .target(name: "FluenceData"),
        .testTarget(name: "FluenceDataTests", dependencies: ["FluenceData"]),
        .target(name: "FluenceXPC"),
        .target(name: "FluenceTools"),
        .testTarget(name: "FluenceToolsTests", dependencies: ["FluenceTools", "FluenceXPC"]),
        .target(name: "AudioRelay", publicHeadersPath: "include", linkerSettings: [.linkedFramework("CoreAudio")]),
        .target(name: "FluenceAI"),
        .testTarget(name: "FluenceAITests", dependencies: ["FluenceAI"]),
        .target(name: "FluenceFiles"),
        .testTarget(name: "FluenceFilesTests", dependencies: ["FluenceFiles"]),
    ]
)
