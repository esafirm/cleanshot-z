// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CleanshotZ",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(name: "CleanshotZ"),
        .testTarget(name: "CleanshotZTests", dependencies: ["CleanshotZ"]),
    ]
)
