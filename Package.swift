// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cave",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "CaveApp", targets: ["CaveApp"]),
        .executable(name: "cave", targets: ["cave-cli"]),
        .library(name: "CaveCore", targets: ["CaveCore"]),
    ],
    targets: [
        .target(
            name: "CaveCore",
            resources: [.copy("Resources/recipes.json")]
        ),
        .executableTarget(name: "CaveApp", dependencies: ["CaveCore"]),
        .executableTarget(name: "cave-cli", dependencies: ["CaveCore"]),
        .testTarget(name: "CaveCoreTests", dependencies: ["CaveCore"]),
    ]
)
