// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "audioctrl-rate-lock",
    platforms: [.macOS(.v12)],
    products: [
        // The module keeps the original's name; the program gets its own, so
        // that it can be installed next to the original `audioctrl`.
        .executable(name: "audioctrl-rate-lock", targets: ["audioctrl"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
    ],
    targets: [
        .executableTarget(
            name: "audioctrl",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Sources/audioctrl",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
            ]
        ),
        .testTarget(
            name: "audioctrlTests",
            dependencies: ["audioctrl"],
            path: "Tests/audioctrlTests",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
            ]
        ),
    ]
)
