// swift-tools-version: 6.2
import PackageDescription

// SwiftSyntax is deliberately outside the production dependency graph.
let package = Package(
    name: "FTLSReference",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "FTLSParser", targets: ["FTLSParser"])],
    dependencies: [
        .package(name: "FTLS", path: ".."),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
    ],
    targets: [
        .target(name: "FTLSParser", dependencies: [
            .product(name: "FTLSCore", package: "FTLS"),
            .product(name: "SwiftSyntax", package: "swift-syntax"),
            .product(name: "SwiftParser", package: "swift-syntax"),
            .product(name: "SwiftOperators", package: "swift-syntax"),
            .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
        ]),
        .testTarget(name: "Differential", dependencies: [
            "FTLSParser", .product(name: "FTLS", package: "FTLS"),
        ]),
    ]
)
