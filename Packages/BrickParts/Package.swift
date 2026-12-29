// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrickParts",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "BrickParts", targets: ["BrickParts"])],
    targets: [
        // Pixel loops are unusably slow without optimisation, so debug builds optimise this target too.
        .target(name: "BrickParts", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .testTarget(name: "BrickPartsTests", dependencies: ["BrickParts"]),
    ]
)
