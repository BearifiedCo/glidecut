// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Glidecut",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Glidecut", targets: ["Glidecut"])],
    targets: [
        .executableTarget(name: "Glidecut"),
        .testTarget(name: "GlidecutTests", dependencies: ["Glidecut"])
    ]
)
