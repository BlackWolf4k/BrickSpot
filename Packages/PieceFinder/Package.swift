// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PieceFinder",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "PieceFinder", targets: ["PieceFinder"]),
        .executable(name: "findtool", targets: ["findtool"]),
    ],
    dependencies: [.package(path: "../BrickParts"), .package(path: "../Depot")],
    targets: [
        // Pixel loops are unusably slow without optimisation, so debug builds optimise this target too.
        .target(name: "PieceFinder", dependencies: ["BrickParts"], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "findtool", dependencies: ["PieceFinder", "BrickParts", "Depot"]),
        .testTarget(name: "PieceFinderTests", dependencies: ["PieceFinder", "BrickParts"]),
    ]
)
