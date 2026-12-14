// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Navigator",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Navigator", targets: ["NavigatorApp"])],
    targets: [
        .target(name: "NavigatorCore", resources: [.process("Resources")]),
        .executableTarget(name: "NavigatorApp", dependencies: ["NavigatorCore"], resources: [.process("Resources")]),
        .testTarget(name: "NavigatorCoreTests", dependencies: ["NavigatorCore", "NavigatorApp"])
    ]
)
