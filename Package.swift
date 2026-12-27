// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FitVault",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "FitVaultCore", targets: ["FitVaultCore"]),
        .library(name: "FitVaultMCP", targets: ["FitVaultMCP"]),
        .library(name: "FitVaultLive", targets: ["FitVaultLive"]),
        .executable(name: "fitvault", targets: ["fitvault"]),
        .executable(name: "fitvault-mcp", targets: ["fitvault-mcp"]),
        .executable(name: "fitvault-watch", targets: ["fitvault-watch"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Fayorg/swift-garmin-personal-api.git", from: "0.2.0"),
        .package(url: "https://github.com/Fayorg/GRDB.swift.git", exact: "7.12.1-sqlcipher"),
        .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", from: "4.22.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1"),
    ],
    targets: [
        .target(name: "BrowserCallback"),
        .target(
            name: "BackupStores",
            dependencies: ["BrowserCallback"]
        ),
        .target(
            name: "GarminConnectWeb",
            dependencies: [
                "BrowserCallback",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
            ]
        ),
        .target(
            name: "FitVaultCore",
            dependencies: [
                "BackupStores",
                "GarminConnectWeb",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
                .product(name: "GarminFIT", package: "swift-garmin-personal-api"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "SQLCipher", package: "SQLCipher.swift"),
            ]
        ),
        .target(
            name: "FitVaultMCP",
            dependencies: [
                "FitVaultCore",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
                .product(name: "GarminFIT", package: "swift-garmin-personal-api"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        .target(name: "FitVaultLive"),
        .executableTarget(
            name: "fitvault-watch",
            dependencies: ["FitVaultLive"]
        ),
        .executableTarget(
            name: "fitvault-mcp",
            dependencies: ["FitVaultMCP"]
        ),
        .executableTarget(
            name: "fitvault",
            dependencies: [
                "FitVaultCore",
                "FitVaultMCP",
                .product(name: "GarminFIT", package: "swift-garmin-personal-api"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "BackupStoresTests",
            dependencies: ["BackupStores", "BrowserCallback"]
        ),
        .testTarget(
            name: "GarminConnectWebTests",
            dependencies: [
                "GarminConnectWeb",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
            ]
        ),
        .testTarget(
            name: "FitVaultCoreTests",
            dependencies: [
                "FitVaultCore",
                "BackupStores",
                "GarminConnectWeb",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
                .product(name: "GarminFIT", package: "swift-garmin-personal-api"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "FitVaultLiveTests",
            dependencies: ["FitVaultLive"]
        ),
        .testTarget(
            name: "FitVaultMCPTests",
            dependencies: [
                "FitVaultMCP",
                "FitVaultCore",
                "BackupStores",
                "GarminConnectWeb",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
                .product(name: "GarminFIT", package: "swift-garmin-personal-api"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
    ]
)
