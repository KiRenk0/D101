// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "D101Core",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(name: "D101Core", targets: ["D101Core"]),
    ],
    targets: [
        .target(
            name: "D101Core",
            resources: [
                .copy("Resources/data"),
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z"),
            ]
        ),
        .testTarget(
            name: "D101CoreTests",
            dependencies: ["D101Core"]
        ),
    ]
)
