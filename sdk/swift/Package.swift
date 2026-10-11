// swift-tools-version: 6.0

import PackageDescription

// The Dock widget SDK for Fluence Launcher.
//
// One dynamic module, `VehlaDockWidgetSDK`, keeps the module and type names of the SDK existing Dock widgets were
// built against, so those widgets compile unchanged and rebuilt bundles load against the app's embedded copy. The
// same module also carries the Fluence-named aliases and a small SwiftUI kit. It is dynamic on purpose: a bundle
// must use the app's copy of these classes, not its own.
let package = Package(
    name: "FluenceDockWidgetSDK",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "VehlaDockWidgetSDK", type: .dynamic, targets: ["VehlaDockWidgetSDK"]),
    ],
    targets: [
        .target(name: "VehlaDockWidgetSDK"),
        .testTarget(name: "VehlaDockWidgetSDKTests", dependencies: ["VehlaDockWidgetSDK"]),
    ]
)
