// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Depot",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "Depot", targets: ["Depot"]),
        .executable(name: "depottool", targets: ["depottool"]),
    ],
    targets: [
        .target(name: "Depot"),
        .executableTarget(name: "depottool", dependencies: ["Depot"]),
        .testTarget(name: "DepotTests", dependencies: ["Depot"]),
    ]
)
