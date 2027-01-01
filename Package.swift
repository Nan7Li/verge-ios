// swift-tools-version:5.9
// Only for running the core tests with `swift test`; the app is built from project.yml.
import PackageDescription

let package = Package(
    name: "VergeCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "VergeCore", path: "Sources/Core"),
        .testTarget(name: "CoreTests", dependencies: ["VergeCore"], path: "Tests/CoreTests"),
    ]
)
