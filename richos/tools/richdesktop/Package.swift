// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RichDesktop",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "RichDesktopCore", targets: ["RichDesktopCore"]),
        .executable(name: "RichDesktop", targets: ["RichDesktopApp"]),
    ],
    targets: [
        .target(name: "RichDesktopCore"),
        .executableTarget(name: "RichDesktopApp", dependencies: ["RichDesktopCore"]),
        .testTarget(name: "RichDesktopCoreTests", dependencies: ["RichDesktopCore"]),
        .testTarget(name: "RichDesktopAppTests", dependencies: ["RichDesktopApp"]),
    ]
)
