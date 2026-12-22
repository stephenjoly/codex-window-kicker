// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WindowKicker",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "WindowKickerCore", targets: ["WindowKickerCore"]),
    ],
    targets: [
        .target(name: "WindowKickerCore"),
        .testTarget(
            name: "WindowKickerCoreTests",
            dependencies: ["WindowKickerCore"]
        ),
    ]
)
