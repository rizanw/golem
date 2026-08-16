// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "headless-mac",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "headlessd", targets: ["headlessd"]),
        .executable(name: "headless-agent", targets: ["headless-agent"]),
        .executable(name: "headless", targets: ["headless"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "HeadlessCore"),
        .target(name: "HeadlessSystem", dependencies: ["HeadlessCore"]),
        .executableTarget(
            name: "headlessd",
            dependencies: ["HeadlessCore", "HeadlessSystem"],
            // The web console ships inside the binary, so install copies nothing new.
            resources: [.embedInCode("Web/index.html")]
        ),
        .executableTarget(name: "headless-agent", dependencies: ["HeadlessCore", "HeadlessSystem"]),
        .executableTarget(name: "headless", dependencies: [
            "HeadlessCore", "HeadlessSystem",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .testTarget(name: "HeadlessCoreTests", dependencies: ["HeadlessCore"]),
        .testTarget(name: "HeadlessIntegrationTests", dependencies: ["HeadlessCore", "HeadlessSystem", "headlessd", "headless", "headless-agent"]),
    ]
)
