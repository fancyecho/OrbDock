// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OrbDock",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "OrbDock", targets: ["OrbDock"])
    ],
    targets: [
        .executableTarget(
            name: "OrbDock",
            path: "Sources/OrbDock",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "OrbDockTests",
            dependencies: ["OrbDock"],
            path: "Tests/OrbDockTests",
            exclude: ["Fixtures"]
        )
    ]
)
