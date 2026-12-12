// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CleanshotZ",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "CleanshotZ",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            // The app bundle keeps Sparkle.framework in Contents/Frameworks. A plain build keeps it next to the binary.
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
            ])]
        ),
        .testTarget(name: "CleanshotZTests", dependencies: ["CleanshotZ"]),
    ]
)
