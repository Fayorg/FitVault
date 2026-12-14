// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FitVault",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "FitVaultCore", targets: ["FitVaultCore"]),
        .executable(name: "fitvault", targets: ["fitvault"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Fayorg/swift-garmin-personal-api.git", from: "0.1.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
    ],
    targets: [
        .target(
            name: "FitVaultCore",
            dependencies: [
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .executableTarget(
            name: "fitvault",
            dependencies: [
                "FitVaultCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "FitVaultCoreTests",
            dependencies: [
                "FitVaultCore",
                .product(name: "GarminPersonalAPI", package: "swift-garmin-personal-api"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
    ]
)
