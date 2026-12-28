// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MCPStudio",
    defaultLocalization: "de",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MCPStudio", targets: ["MCPStudio"]),
        .executable(name: "MCPDemo", targets: ["MCPDemo"]),
        .executable(name: "MCPRecorder", targets: ["MCPRecorder"])
    ],
    targets: [
        .target(name: "MCPCore", resources: [.process("Resources")]),
        .executableTarget(name: "MCPStudio", dependencies: ["MCPCore"]),
        .executableTarget(name: "MCPDemo", dependencies: ["MCPCore"]),
        .executableTarget(name: "MCPRecorder"),
        .testTarget(name: "MCPCoreTests", dependencies: ["MCPCore", "MCPDemo"], resources: [.copy("Fixtures")])
    ]
)
