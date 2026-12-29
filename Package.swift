// swift-tools-version: 6.2
import PackageDescription

// Some Linux toolchains put writable Swift metadata in .rodata. Keep
// code on separate pages without imposing unsafe flags on library users.
let hostLink: [LinkerSetting] = [
    .unsafeFlags(["-use-ld=bfd", "-Xlinker", "-z", "-Xlinker", "separate-code"], .when(platforms: [.linux])),
]

let package = Package(
    name: "FTLS",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "FTLSRuntime", targets: ["FTLSRuntime"]),
        .library(name: "FTLSCore", targets: ["FTLSCore"]),
        .library(name: "FTLS", targets: ["FTLS"]),
        .executable(name: "swiftc", targets: ["Driver"]),
        .executable(name: "Benchmarks", targets: ["Benchmarks"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    ],
    targets: [
        .target(name: "FTLSRuntime"),
        .target(name: "FTLSCore"),
        .target(name: "FTLS", dependencies: ["FTLSCore"]),
        .executableTarget(name: "Driver", dependencies: [
            "FTLS", .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ], linkerSettings: hostLink),
        .executableTarget(name: "Benchmarks", dependencies: [
            "FTLS", .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ], linkerSettings: hostLink),
        .testTarget(name: "FTLSTests", dependencies: ["FTLS", "FTLSCore"], linkerSettings: hostLink),
    ]
)
