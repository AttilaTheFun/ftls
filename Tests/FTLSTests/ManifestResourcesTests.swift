import Foundation
import FTLS
import Testing

private typealias Manifest = WasmPackageSession.Manifest
private let inputs = ["Sources/Core/Read.swift", "Sources/A/View.swift", "Sources/B/Use.swift", "Tests/Spec/T.swift"]
private let inventory = [
    "Sources/B/Asset/Note.txt", "Sources/A/Art/Note.txt",
    "Resources/Palette/Tints/Blue.dat", "Resources/Palette/One.txt", "Tests/Spec/Fixture.txt",
]
private let package = """
    // swift-tools-version: 6.2
    import PackageDescription
    let package = Package(
        name: "Atlas",
        products: [.library(name: "Pair", targets: ["B", "A"]), .library(name: "Core", targets: ["Core"])],
        targets: [
            .target(name: "Core", path: ".", exclude: ["Editor.swift", "Tests", "Sources/A", "Sources/B"],
                    sources: ["Sources/Core"], resources: [.copy("Resources/Palette")]),
            .target(name: "A", dependencies: ["Core"], resources: [.copy("Art/Note.txt")]),
            .target(name: "B", dependencies: ["Core"], resources: [.copy("Asset/Note.txt")]),
            .testTarget(name: "Spec", dependencies: ["A"], resources: [.copy("Fixture.txt")])
        ]
    )
    """

private func read(_ text: String = package, _ resources: [String] = inventory, paths: [String] = inputs,
                  withheld: [String] = ["Editor.swift"]) throws -> Manifest {
    try Manifest(.init(name: "Package.swift", source: text), paths: paths, withheldPaths: withheld,
                 resourcePaths: resources)
}

@Test func copiedResourcesFollowTheProductClosure() throws {
    let manifest = try read()
    #expect(manifest.unassignedPaths == ["Editor.swift"])
    let selected = try manifest.selection(package: "local", product: "Pair", kind: .library)
    let reversed = try read(package, inventory.reversed(), paths: inputs.reversed())
    #expect(try reversed.selection(package: "local", product: "Pair", kind: .library) == selected)
    #expect(selected.targets.map(\.name) == ["Core", "B", "A"])
    #expect(selected.targets.flatMap(\.paths) == [inputs[0], inputs[2], inputs[1]])
    let files = selected.resources
    #expect(files == manifest.products[0].resources)
    #expect(files.map(\.target) == ["A", "B", "Core", "Core"])
    #expect(files.map(\.root) == [inventory[1], inventory[0], "Resources/Palette", "Resources/Palette"])
    #expect(files.map(\.path) == [inventory[1], inventory[0], inventory[3], inventory[2]])
    #expect(files.map(\.destination) == ["Note.txt", "Note.txt", "Palette/One.txt", "Palette/Tints/Blue.dat"])
    let base = try manifest.selection(package: "local", product: "Core", kind: .library)
    #expect(base.resources == Array(files.suffix(2)))
    let missing = try WasmPackageSession.Selection(product: selected.product, targets: selected.targets)
    #expect(selected != missing)
    let changed = try read(package, inventory + ["Resources/Palette/more"])
    #expect(try changed.selection(package: "local", product: "Pair", kind: .library) != selected)
    do {
        _ = try selected.makeSession(sources: [])
        Issue.record("compiled without resource bytes")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("target 'A'"))
        #expect(error.message.contains(inventory[1]))
    }
}

@Test func copiedResourcesRequireAnExplicitInventory() throws {
    #expect(throws: CompilerDiagnostic.self) {
        try Manifest(.init(name: "Package.swift", source: package), paths: inputs + ["Editor.swift"])
    }
    for clause in ["[]", #"[.process("Resources/Palette")]"#, "[value]", #"[.copy("Other")]"#,
                   #"[.copy("Resources/Palette"), .copy("Resources/Palette/Tints")]"#,
                   #"[.copy("Resources/Palette"), .copy("Sources/A/Art/Note.txt")]"#,
                   #"[.copy("Resources/Palette"), .copy("Tests")]"#] {
        let edited = package.replacingOccurrences(of: #"[.copy("Resources/Palette")]"#, with: clause)
        #expect(throws: CompilerDiagnostic.self) { try read(edited) }
    }
    #expect(try read(package, inventory + ["Unclaimed.png"]).unclaimedPaths == ["Unclaimed.png"])
    #expect(throws: CompilerDiagnostic.self) { try read(package, Array(inventory.dropLast())) }
    #expect(throws: CompilerDiagnostic.self) { try read(package, paths: inputs + ["Editor.swift"]) }
    #expect(throws: CompilerDiagnostic.self) { try read(package, withheld: ["Other.swift"]) }
    let visible = package.replacingOccurrences(of: #""Editor.swift", "#, with: "")
    #expect(throws: CompilerDiagnostic.self) { try read(visible) }
    #expect(throws: CompilerDiagnostic.self) { try read(package, paths: inputs + ["Resources/Palette/X.swift"]) }
}

@Test func copiedResourceAliasesAndLimits() throws {
    let prefix = "Resources/Palette/"
    for path in ["", ".", "..", "/x", "a//b", "a/./b", "a/../b", "a\u{0}", "a\\b", "a:b", "a%2Fb",
                 "x.SWIFT", ".git/t", "en.lproj/Message", "One.txt", "one.TXT", "Tints",
                 "tints/more", "One.txt/Child.dat", "bad.", String(repeating: "a", count: 256)] {
        #expect(throws: CompilerDiagnostic.self) { try read(package, inventory + [prefix + path]) }
    }
    for path in ["", "/x", "Editor.swift", "Package.swift", "Sources/Core/Read.swift", "NUL\u{0}"] {
        #expect(throws: CompilerDiagnostic.self) { try read(package, inventory + [path]) }
    }
    for extra in [["Café", "Cafe\u{301}"], ["Café/1", "Cafe\u{301}/2"], ["Straße", "STRASSE"]] {
        #expect(throws: CompilerDiagnostic.self) { try read(package, inventory + extra.map { prefix + $0 }) }
    }
    let maximum = inventory + (inventory.count..<128).map { prefix + String($0) }
    #expect(try read(package, maximum).products[0].resources.count == 127)
    do {
        _ = try read(package, maximum + [prefix + "excess"])
        Issue.record("accepted 129 resources")
    } catch let error as CompilerDiagnostic { #expect(error.message.contains("128 resource files")) }
}

@Test func bundleRootsCannotMerge() throws {
    for suffix in ["Palette", "palette", "PALETTE", "Info.plist", "INFO.PLIST"] {
        let file = "More/" + suffix
        let text = package.replacingOccurrences(of: #".copy("Resources/Palette")"#,
            with: #".copy("Resources/Palette"), .copy("\#(file)")"#)
        for path in [file, file + "/Else.txt"] {
            #expect(throws: CompilerDiagnostic.self) { try read(text, inventory + [path]) }
        }
    }
    for path in ["", ".", "..", "/x", "a//b", "a/./b", "a/../b", "a\u{0}", "Word.swift", "a/"] {
        let text = package.replacingOccurrences(of: "Resources/Palette", with: path)
        #expect(throws: CompilerDiagnostic.self) { try read(text) }
    }
}

@Test func inventoryIsNotABundle() throws {
    let extras = ["README.md", "LICENSE", ".gitignore", ".DS_Store", "Misc/Note:1", "Misc/A", "Misc/a",
                  "Files/en.lproj/Other", "Café", "Cafe\u{301}"]
    let order = extras.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    let local = try read(package, inventory + extras.reversed())
    #expect(local.unclaimedPaths.map { Array($0.utf8) } == order.map { Array($0.utf8) })
    #expect(try local.products[0].resources == read().products[0].resources)
    #expect(try local.products[1].resources == read().products[1].resources)
    for hidden in [".gitkeep", "Tints/.DS_Store"] {
        let path = "Resources/Palette/" + hidden
        do {
            _ = try read(package, inventory + extras + [path])
            Issue.record("silently dropped \(path)")
        } catch let error as CompilerDiagnostic { #expect(error.message.contains(path)) }
    }
    let full = inventory + (inventory.count..<1024).map { ".build/\($0)" }
    #expect(try read(package, full).unclaimedPaths.count == 1019)
    do {
        _ = try read(package, full + ["README.md"])
        Issue.record("accepted 1,025 file names")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("1025"))
        #expect(error.message.contains("1024"))
        #expect(error.message.contains(".build"))
        #expect(error.message.contains("1019"))
    }
}
