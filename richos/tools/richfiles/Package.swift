// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RichFiles",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "RichFilesCore", targets: ["RichFilesCore"]),
        .library(name: "RichFilesBrowser", targets: ["RichFiles"]),
        .library(name: "RichFilesIntegration", type: .dynamic, targets: ["RichFilesIntegration"]),
        .executable(name: "RichFiles", targets: ["RichFilesApp"]),
        .executable(name: "RichGlance", targets: ["RichGlance"]),
        .executable(name: "RichGlanceCaptureHelper", targets: ["RichGlanceCaptureHelper"]),
        .executable(name: "RichFilesWindowGestures", targets: ["RichFilesWindowGestures"])
    ],
    dependencies: [.package(path: "../richdesktop")],
    targets: [
        .target(name: "RichFilesCore"),
        .target(name: "RichFiles", dependencies: ["RichFilesCore", .product(name: "RichDesktopCore", package: "richdesktop")]),
        .executableTarget(name: "RichFilesApp", dependencies: ["RichFiles"]),
        // RichGlance's scrolling capture compares every pixel of each view while the page scrolls; at -Onone
        // that takes over a second a view and auto scroll falls behind, so even a development build of
        // it is optimized.
        .executableTarget(name: "RichGlance", dependencies: ["RichFilesCore"],
                          swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "RichGlanceCaptureHelper", dependencies: ["RichFilesCore"]),
        .executableTarget(name: "RichFilesWindowGestures", dependencies: ["RichFilesCore"]),
        .target(name: "RichFilesIntegration", dependencies: ["RichFiles", "RichFilesCore"]),
        .testTarget(name: "RichFilesCoreTests", dependencies: ["RichFilesCore"], resources: [.copy("Fixtures/Glance")]),
        .testTarget(name: "RichFilesTests", dependencies: ["RichFiles", "RichFilesCore"]),
        .testTarget(name: "RichGlanceTests", dependencies: ["RichGlance"])
    ]
)
