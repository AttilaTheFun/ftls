// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Notebook",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "MyApp", targets: ["MyApp"]),
        .executable(name: "MyCLI", targets: ["MyCLI"]),
        .library(name: "ProjectLibrary", targets: ["ProjectLibrary"])
    ],
    targets: [
        .executableTarget(name: "MyApp", dependencies: ["ProjectLibrary"]),
        .executableTarget(name: "MyCLI", dependencies: ["ProjectLibrary"]),
        .target(
            name: "ProjectLibrary", path: ".",
            exclude: ["Editor.swift", "Tests", "Sources/MyApp", "Sources/MyCLI"],
            sources: ["Sources/ProjectLibrary"],
            resources: [.copy("Resources/ProjectLibrary")]),
        .testTarget(name: "ProjectLibraryTests", dependencies: ["ProjectLibrary"], path: "Tests/ProjectLibrary")
    ]
)
