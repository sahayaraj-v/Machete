// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MachOParser",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MachOParser", targets: ["MachOParser"]),
        .executable(name: "binspect", targets: ["binspect"]),
    ],
    targets: [
        .target(name: "MachOParser"),
        .executableTarget(name: "binspect", dependencies: ["MachOParser"]),
        .testTarget(name: "MachOParserTests", dependencies: ["MachOParser"]),
    ]
)
