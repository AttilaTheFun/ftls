// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ScoreExample",
    products: [.library(name: "ScoreKit", targets: ["GameLogic"])],
    targets: [
        .target(name: "GameLogic", dependencies: ["Arithmetic"]),
        .target(name: "Arithmetic"),
    ]
)
