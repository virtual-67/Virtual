// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WinMacVirtual",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "WinMacVirtual",
            path: "Sources/WinMacVirtual"
        ),
        .testTarget(name: "WinMacVirtualTests", dependencies: ["WinMacVirtual"])
    ]
)
