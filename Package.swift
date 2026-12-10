// swift-tools-version: 6.0
// Machete builds with SwiftPM and the Command Line Tools alone; Xcode is not needed.
//
//   swift run Machete [file…]       run the app straight from the build folder
//   scripts/run.sh [file…]          build build/Machete.app and open it
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

let package = Package(
    name: "Machete",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Machete", targets: ["Machete"])],
    dependencies: [.package(url: "https://github.com/sahayaraj-v/MachOParser.git", from: "1.0.0")],
    targets: [
        .executableTarget(
            name: "Machete",
            dependencies: [.product(name: "MachOParser", package: "MachOParser")],
            path: "App",
            resources: [.copy("Resources/AppIcon.icns")], // for `swift run`; the .app uses Contents/Resources
            linkerSettings: [
                // Embed Info.plist in the executable, so that an unbundled `swift run` still has a
                // bundle identifier and document types.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", "\(root)/Config/Info.plist"]),
            ]),
    ]
)
