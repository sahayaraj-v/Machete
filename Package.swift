// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BinaryInspector",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MachOParser", targets: ["MachOParser"]),
        .executable(name: "binspect", targets: ["binspect"]),
        .executable(name: "BinaryInspector", targets: ["BinaryInspectorApp"]),
    ],
    targets: [
        .target(name: "MachOParser"),
        .executableTarget(name: "binspect", dependencies: ["MachOParser"]),
        .executableTarget(name: "BinaryInspectorApp", dependencies: ["MachOParser"]),
        .testTarget(name: "MachOParserTests", dependencies: ["MachOParser"]),
    ]
)
