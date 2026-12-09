// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "swift-nexus",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "Nexus", targets: ["Nexus"]),
        .library(name: "NexusRouter", targets: ["NexusRouter"]),
        .library(name: "NexusHummingbird", targets: ["NexusHummingbird"]),
        .library(name: "NexusTest", targets: ["NexusTest"]),
    ],
    traits: [
        // Disable default traits (`traits: []`) to skip fetching Hummingbird and SwiftNIO when you only use the core.
        .trait(name: "Hummingbird", description: "The NexusHummingbird adapter and its Hummingbird dependency."),
        .default(enabledTraits: ["Hummingbird"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/apple/swift-http-types.git",
            from: "1.0.0"
        ),
        .package(
            url: "https://github.com/hummingbird-project/hummingbird.git",
            from: "2.0.0"
        ),
        .package(
            url: "https://github.com/hummingbird-project/hummingbird-websocket.git",
            from: "2.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-crypto.git",
            from: "3.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-metrics.git",
            from: "2.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-log.git",
            from: "1.0.0"
        ),
        .package(
            url: "https://github.com/apple/swift-nio.git",
            from: "2.77.0"
        ),
        .package(
            url: "https://github.com/typelift/SwiftCheck.git",
            from: "0.12.0"
        ),
    ],
    targets: [
        .systemLibrary(
            name: "CNexusZlib",
            providers: [.apt(["zlib1g-dev"]), .brew(["zlib"])]
        ),
        // MARK: Core

        .target(
            name: "Nexus",
            dependencies: [
                "CNexusZlib",
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux])
                ),
                .product(name: "Metrics", package: "swift-metrics"),
            ]
        ),

        // MARK: Router DSL

        .target(
            name: "NexusRouter",
            dependencies: [
                "Nexus",
            ]
        ),

        // MARK: Hummingbird Adapter

        .target(
            name: "NexusHummingbird",
            dependencies: [
                "Nexus",
                "NexusRouter",
                .product(name: "Hummingbird", package: "hummingbird", condition: .when(traits: ["Hummingbird"])),
                .product(
                    name: "HummingbirdWebSocket",
                    package: "hummingbird-websocket",
                    condition: .when(traits: ["Hummingbird"])
                ),
                .product(name: "Logging", package: "swift-log", condition: .when(traits: ["Hummingbird"])),
            ]
        ),

        // MARK: Test Helpers

        .target(
            name: "NexusTest",
            dependencies: [
                "Nexus",
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),

        // MARK: Tests

        .testTarget(
            name: "NexusTests",
            dependencies: [
                "CNexusZlib",
                "Nexus",
                "NexusRouter",
                "NexusTest",
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "SwiftCheck", package: "SwiftCheck"),
            ]
        ),
        .testTarget(
            name: "NexusRouterTests",
            dependencies: [
                "Nexus",
                "NexusRouter",
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .testTarget(
            name: "NexusHummingbirdTests",
            dependencies: [
                "Nexus",
                "NexusRouter",
                "NexusHummingbird",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
                .product(name: "HummingbirdWSTesting", package: "hummingbird-websocket"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        // MARK: Streaming Transport Tests
        .testTarget(
            name: "NexusStreamingTests",
            dependencies: [
                "Nexus",
                "NexusHummingbird",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
            ]
        ),
    ]
)
