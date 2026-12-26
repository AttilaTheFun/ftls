// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FTLS",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "FTLS", targets: ["FTLS"]),
        .executable(name: "swiftc", targets: ["Driver"]),
        .executable(name: "Benchmarks", targets: ["Benchmarks"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    ],
    targets: [
        .target(name: "FTLSCore"),
        .target(name: "FTLSParser", dependencies: [
            "FTLSCore",
            .product(name: "SwiftSyntax", package: "swift-syntax"),
            .product(name: "SwiftParser", package: "swift-syntax"),
            .product(name: "SwiftOperators", package: "swift-syntax"),
            .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
        ]),
        .target(name: "FTLS", dependencies: ["FTLSCore", "FTLSParser"]),
        .executableTarget(name: "Driver", dependencies: [
            "FTLS", .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .executableTarget(name: "Benchmarks", dependencies: [
            "FTLS", .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .testTarget(name: "FTLSTests", dependencies: ["FTLS", "FTLSCore"]),
    ]
)
