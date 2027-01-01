// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Swatches",
    products: [
        .library(name: "SwatchKit", targets: ["Paint"]),
        .executable(name: "Report", targets: ["PrintCount"]),
    ],
    targets: [
        .target(name: "Paint", resources: [.copy("Resources/Palette")]),
        .executableTarget(name: "PrintCount", dependencies: ["Paint"],
                          resources: [.copy("Resources/Caption.txt")]),
    ]
)
