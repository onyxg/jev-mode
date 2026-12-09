// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Jev",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Jev", targets: ["JevApp"]),
        .executable(name: "jev-probe", targets: ["JevProbe"])
    ],
    targets: [
        .target(name: "JevCore"),
        .executableTarget(name: "JevApp", dependencies: ["JevCore"]),
        .executableTarget(name: "JevProbe", dependencies: ["JevCore"]),
        .testTarget(name: "JevCoreTests", dependencies: ["JevCore"])
    ],
    swiftLanguageModes: [.v5]
)
