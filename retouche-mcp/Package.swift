// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RetoucheMCP",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "retouche-mcp", targets: ["retouche-mcp"]),
        .executable(name: "retouche", targets: ["retouche"]),
    ],
    dependencies: [
        .package(path: "../Packages/RetoucheCore"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.0.0"),
    ],
    targets: [
        .target(
            name: "RetoucheMCP",
            dependencies: [
                .product(name: "RetoucheCore", package: "RetoucheCore"),
                .product(name: "MCP", package: "swift-sdk"),
                // FileDescriptor, for stdio. macOS has it in its System framework.
                .product(name: "SystemPackage", package: "swift-system", condition: .when(platforms: [.linux])),
            ]
        ),
        .executableTarget(
            name: "retouche-mcp",
            dependencies: ["RetoucheMCP"]
        ),
        .executableTarget(
            name: "retouche",
            dependencies: [
                .product(name: "RetoucheCore", package: "RetoucheCore"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "RetoucheMCPTests",
            dependencies: [
                "RetoucheMCP",
                "retouche-mcp",
                "retouche",
                .product(name: "RetoucheCore", package: "RetoucheCore"),
                .product(name: "MCP", package: "swift-sdk"),
                // FileDescriptor, for the stdio client. macOS has it in its System framework.
                .product(name: "SystemPackage", package: "swift-system", condition: .when(platforms: [.linux])),
            ]
        ),
    ]
)
