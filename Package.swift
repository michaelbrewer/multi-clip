// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "multi-clip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MultiClipCore", targets: ["MultiClipCore"]),
        .executable(name: "mclip", targets: ["mclip"]),
        .executable(name: "MultiClipApp", targets: ["MultiClipApp"])
    ],
    targets: [
        .target(
            name: "MultiClipCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "mclip",
            dependencies: ["MultiClipCore"]
        ),
        .executableTarget(
            name: "MultiClipApp",
            dependencies: ["MultiClipCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "MultiClipCoreTests",
            dependencies: ["MultiClipCore"]
        )
    ]
)
