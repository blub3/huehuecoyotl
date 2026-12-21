// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "HuehuecoyotlPlayback",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16)],
    products: [
        .library(name: "HuehuecoyotlPlayback", targets: ["HuehuecoyotlPlayback"])
    ],
    targets: [
        .target(name: "HuehuecoyotlPlayback"),
        .testTarget(
            name: "HuehuecoyotlPlaybackTests",
            dependencies: ["HuehuecoyotlPlayback"]
        )
    ]
)
