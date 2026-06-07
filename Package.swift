// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "WebcamUtilityBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "WebcamUtilityBar", targets: ["WebcamUtilityBar"])
    ],
    targets: [
        .executableTarget(
            name: "WebcamUtilityBar",
            path: "Sources/WebcamUtilityBar"
        )
    ]
)
