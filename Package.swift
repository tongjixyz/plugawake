// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ac-keepawake",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(name: "ac-keepawake", targets: ["ac-keepawake"])
    ],
    targets: [
        .executableTarget(
            name: "ac-keepawake",
            path: "Sources/ac-keepawake",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Foundation")
            ]
        )
    ]
)
