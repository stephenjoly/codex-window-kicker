// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WindowKicker",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WindowKickerCore", targets: ["WindowKickerCore"]),
        .executable(name: "WindowKicker", targets: ["WindowKickerApp"]),
    ],
    targets: [
        .target(name: "WindowKickerCore"),
        .executableTarget(name: "WindowKickerApp", dependencies: ["WindowKickerCore"]),
        .testTarget(
            name: "WindowKickerCoreTests",
            dependencies: ["WindowKickerCore"]
        ),
    ]
)
