// Compare against a trusted fixture's swift package describe --type json.
// Build this tool with the FTLS library. Never evaluate an unfamiliar
// Package.swift for this comparison.
import Foundation
import FTLS

struct Description: Decodable {
    struct Product: Decodable {
        let name: String
        let targets: [String]
        let type: [String: [String]?]
    }
    struct Target: Decodable {
        let name: String
        let path: String
        let sources: [String]
        let target_dependencies: [String]?
        let product_memberships: [String]?
    }
    let name: String
    struct Platform: Decodable {
        let name: String
        let version: String
    }
    let platforms: [Platform]
    let products: [Product]
    let targets: [Target]
}

precondition(CommandLine.arguments.count == 3, "expected a package root and package description JSON path")
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let json = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
let stock = try JSONDecoder().decode(Description.self, from: json)
let source = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
let inventory = ["Sources", "Tests"].flatMap { folder -> [String] in
    let directory = root.appendingPathComponent(folder)
    let paths = FileManager.default.enumerator(atPath: directory.path)?.allObjects as? [String] ?? []
    return paths.filter { $0.hasSuffix(".swift") }.map { folder + "/" + $0 }
}
let parsed = try WasmPackageSession.Manifest(.init(name: "Package.swift", source: source), paths: inventory)
precondition(parsed.name == stock.name)
precondition(parsed.platforms.map(\.name.rawValue) == stock.platforms.map(\.name))
precondition(parsed.platforms.map(\.version) == stock.platforms.map(\.version))
precondition(parsed.products.map(\.name) == stock.products.map(\.name))
for (product, expected) in zip(parsed.products, stock.products) {
    let kind = product.kind == .library ? "library" : "executable"
    precondition(expected.type.keys.sorted() == [kind])
    precondition([product.targets.last!.name] == expected.targets)
    let members = stock.targets.filter { $0.product_memberships?.contains(product.name) == true }
    precondition(product.targets.map(\.name).sorted() == members.map(\.name).sorted())
    for target in product.targets {
        let member = members.first { $0.name == target.name }!
        precondition(target.dependencies == member.target_dependencies ?? [])
        precondition(target.paths == member.sources.map { member.path + "/" + $0 }.sorted())
    }
    print(stock.name, product.name, kind, product.targets.map(\.name).joined(separator: ", "))
}
