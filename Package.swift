// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JamSession",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "JamSessionCore"),
        .executableTarget(name: "JamSession", dependencies: ["JamSessionCore"]),
        .executableTarget(name: "jamprobe", dependencies: ["JamSessionCore"]),
        .testTarget(name: "JamSessionCoreTests", dependencies: ["JamSessionCore"]),
    ]
)
