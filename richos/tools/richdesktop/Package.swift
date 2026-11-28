// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RichDesktop",
    platforms: [.macOS(.v13)],
    products: [.library(name: "RichDesktopCore", targets: ["RichDesktopCore"])],
    targets: [
        .target(name: "RichDesktopCore"),
        .testTarget(name: "RichDesktopCoreTests", dependencies: ["RichDesktopCore"]),
    ]
)
