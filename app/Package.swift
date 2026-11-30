// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Virtual",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Virtual",
            path: "Sources/Virtual"
        ),
        .testTarget(name: "VirtualTests", dependencies: ["Virtual"])
    ]
)
