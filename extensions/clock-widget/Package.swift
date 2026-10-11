// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClockWidget",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ClockWidget", type: .dynamic, targets: ["ClockWidget"])],
    dependencies: [.package(path: "../../sdk/swift")],
    targets: [
        .target(name: "ClockWidget", dependencies: [.product(name: "VehlaDockWidgetSDK", package: "swift")]),
    ]
)
