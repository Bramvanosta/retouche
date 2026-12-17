// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RetoucheCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RetoucheCore", targets: ["RetoucheCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "RetoucheCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "RetoucheCoreTests",
            dependencies: [
                "RetoucheCore",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
    ]
)
