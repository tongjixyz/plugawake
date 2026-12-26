// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "plugawake",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "plugawake", targets: ["plugawake"])
    ],
    targets: [
        .executableTarget(
            name: "plugawake",
            path: "Sources/plugawake",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation")
            ]
        )
    ]
)
