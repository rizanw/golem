// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "golem",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "golemd", targets: ["golemd"]),
        .executable(name: "golem-agent", targets: ["golem-agent"]),
        .executable(name: "golem", targets: ["golem"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "GolemCore"),
        .target(name: "GolemSystem", dependencies: ["GolemCore"]),
        .executableTarget(
            name: "golemd",
            dependencies: ["GolemCore", "GolemSystem"],
            // The web console ships inside the binary, so install copies nothing new.
            resources: [.embedInCode("Web/index.html"), .embedInCode("Web/apple-touch-icon.png")]
        ),
        .executableTarget(name: "golem-agent", dependencies: ["GolemCore", "GolemSystem"]),
        .executableTarget(name: "golem", dependencies: [
            "GolemCore", "GolemSystem",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .testTarget(name: "GolemCoreTests", dependencies: ["GolemCore"]),
        .testTarget(name: "GolemIntegrationTests", dependencies: ["GolemCore", "GolemSystem", "golemd", "golem", "golem-agent"]),
    ]
)
