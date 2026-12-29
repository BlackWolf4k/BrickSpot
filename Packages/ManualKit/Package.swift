// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ManualKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "ManualKit", targets: ["ManualKit"]),
        .executable(name: "manualtool", targets: ["manualtool"]),
    ],
    dependencies: [.package(path: "../BrickParts")],
    targets: [
        // Pixel loops are unusably slow without optimisation, so debug builds optimise this target too.
        .target(name: "ManualKit", dependencies: ["BrickParts"], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "manualtool", dependencies: ["ManualKit"]),
        .testTarget(name: "ManualKitTests", dependencies: ["ManualKit"]),
    ]
)
