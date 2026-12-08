// swift-tools-version: 6.0
// Binary Inspector builds with SwiftPM and the Command Line Tools alone; Xcode is not needed.
//
//   swift run BinaryInspector [file…]   run the app straight from the build folder
//   scripts/run.sh [file…]              build build/BinaryInspector.app and open it
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
    name: "BinaryInspector",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "BinaryInspector", targets: ["BinaryInspector"])],
    dependencies: [.package(path: "Packages/MachOParser")],
    targets: [
        .executableTarget(
            name: "BinaryInspector",
            dependencies: [.product(name: "MachOParser", package: "MachOParser")],
            path: "App",
            linkerSettings: [
                // Embed Info.plist in the executable, so that an unbundled `swift run` still has a
                // bundle identifier and document types.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", "\(root)/Config/Info.plist"]),
            ]),
    ]
)
