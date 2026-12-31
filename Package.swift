// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Viaduct",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "ViaductCore", targets: ["ViaductCore"]),
        .executable(name: "Viaduct", targets: ["Viaduct"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.44.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.2"),
    ],
    targets: [
        .target(
            name: "ViaductCore",
            dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreBluetooth"),
            ]
        ),
        .executableTarget(
            name: "Viaduct",
            dependencies: ["ViaductCore", .product(name: "Sparkle", package: "Sparkle")],
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "ViaductCoreTests",
            dependencies: ["ViaductCore", "Viaduct"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
