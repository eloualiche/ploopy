// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ploopy-agent",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "PloopyCore"),
        .executableTarget(name: "ploopy-agent", dependencies: ["PloopyCore"]),
        .testTarget(name: "PloopyCoreTests", dependencies: ["PloopyCore"]),
        .testTarget(name: "AgentTests", dependencies: ["ploopy-agent"]),
    ]
)
