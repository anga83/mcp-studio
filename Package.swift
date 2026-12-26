// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MCPStudio",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MCPStudio", targets: ["MCPStudio"]),
        .executable(name: "MCPDemo", targets: ["MCPDemo"])
    ],
    targets: [
        .target(name: "MCPCore"),
        .executableTarget(name: "MCPStudio", dependencies: ["MCPCore"]),
        .executableTarget(name: "MCPDemo", dependencies: ["MCPCore"]),
        .testTarget(name: "MCPCoreTests", dependencies: ["MCPCore", "MCPDemo"], resources: [.copy("Fixtures")])
    ]
)
