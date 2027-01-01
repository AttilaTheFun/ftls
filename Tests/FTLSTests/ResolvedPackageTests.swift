import FTLS
import Testing

private typealias Session = WasmPackageSession
private typealias Source = Session.SourcePackage
private typealias Grant = Session.LibraryGrant
private typealias Resolution = Session.ResolvedSelection
private typealias Delivery = Resolution.Delivery
private typealias Target = Session.Selection.Target

private func digest(_ value: UInt8) -> [UInt8] { Array(repeating: value, count: 32) }

private func path(_ module: String) -> String { "Sources/\(module)/Math.swift" }

private let release = "https://example.invalid/Packages/ShadeKit.git"
private let header = "// swift-tools-version: 6.2\nimport PackageDescription\n"

private struct Drawing {
    var rootText = header + """
        let package = Package(name: "Studio", products: [
            .library(name: "Draw", targets: ["Canvas"])
        ], dependencies: [
            .package(url: "https://example.invalid/Packages/ShadeKit.git", from: "1.2.0")
        ], targets: [
            .target(name: "Canvas", dependencies: [.product(name: "Colors", package: "shadekit")])
        ])
        """
    var libraryText = header + """
        let package = Package(name: "Colors", products: [
            .library(name: "Colors", targets: ["Accent", "Shade"])
        ], targets: [
            .target(name: "Shade", dependencies: ["Pigment"]),
            .target(name: "Accent"),
            .target(name: "Pigment")
        ])
        """
    var revision = "library-1"
    var input: UInt8 = 1
    var version = "1.2.3"
    var location = release
    var roots = ["Accent", "Shade"]
    var targets = [Target(name: "Accent", paths: [path("Accent")]),
                   Target(name: "Shade", dependencies: ["Pigment"], paths: [path("Shade")]),
                   Target(name: "Pigment", paths: [path("Pigment")])]
    var canvas = "import Shade\nimport Accent\npublic func tone(_ x: Int32) -> Int32 { accent(shade(x)) }"
    var pigment = "public func base(_ x: Int32) -> Int32 { x + 3 }"
    var shade = """
        import Pigment
        func scale(_ x: Int32) -> Int32 { x * 2 }
        public func shade(_ x: Int32) -> Int32 { scale(base(x)) }
        """
    var accent = "public func accent(_ x: Int32) -> Int32 { x - 1 }"

    func root() throws -> Source {
        try Source(identity: "studio", revision: "edit-1", inputDigest: digest(3),
                   manifest: .init(name: "Package.swift", source: rootText), manifestDigest: digest(4),
                   paths: [path("Canvas")])
    }

    func grant() throws -> Grant {
        let library = try Source(identity: "shadekit", revision: revision, inputDigest: digest(input),
                                 manifest: .init(name: "ShadeKit/Package.swift", source: libraryText),
                                 manifestDigest: digest(2), paths: ["Accent", "Shade", "Pigment"].map(path))
        return try Grant(package: library, location: location, version: version,
                         products: ["Colors": roots], targets: targets)
    }

    func select() throws -> Resolution {
        try Resolution(root: root(), product: "Draw", libraries: [grant()])
    }

    var deliveries: [Delivery] {
        [Delivery(package: "studio", revision: "edit-1", inputDigest: digest(3),
                  sources: [.init(name: path("Canvas"), source: canvas)]),
         Delivery(package: "shadekit", revision: revision, inputDigest: digest(input),
                  sources: [.init(name: path("Pigment"), source: pigment), .init(name: path("Accent"), source: accent),
                            .init(name: path("Shade"), source: shade)])]
    }
}

private func tools(_ compiler: UInt8 = 5) throws -> Session.ToolchainDigests {
    try .init(compiler: digest(compiler), runtime: digest(6))
}

@Test func sourceDependencyReuse() throws {
    var sample = Drawing()
    let selected = try sample.select()
    #expect(selected.modules.map(\.package) == ["shadekit", "shadekit", "shadekit", "studio"])
    #expect(selected.modules.map(\.target.name) == ["Accent", "Pigment", "Shade", "Canvas"])
    #expect(selected.modules.last?.target.dependencies == ["Accent", "Shade"])
    let fresh = try selected.compile(sample.deliveries, toolchain: tools())
    let cache = try #require(fresh.dependencies)
    #expect(fresh.reusedDependencies.isEmpty)
    let repeated = try selected.compile(sample.deliveries.reversed(), toolchain: tools(), reusing: cache)
    #expect(repeated.bytes == fresh.bytes)
    #expect(repeated.reusedDependencies == ["Accent", "Pigment", "Shade"])
    #expect(try selected.compile(sample.deliveries, toolchain: tools(7), reusing: cache).reusedDependencies.isEmpty)

    // Exact source checks defend against a host accidentally repeating an old digest.
    sample.pigment = "public func base(_ x: Int32) -> Int32 { x + 5 }"
    let changed = try selected.compile(sample.deliveries, toolchain: tools(), reusing: cache)
    #expect(changed.reusedDependencies == ["Accent"])
    #expect(changed.bytes != fresh.bytes)
    #expect(try selected.compile(sample.deliveries, toolchain: tools()).bytes == changed.bytes)
    sample = Drawing()
    sample.revision = "library-2"
    #expect(try sample.select().compile(sample.deliveries, toolchain: tools(), reusing: cache).reusedDependencies.isEmpty)
    sample = Drawing()
    sample.input = 8
    #expect(try sample.select().compile(sample.deliveries, toolchain: tools(), reusing: cache).reusedDependencies.isEmpty)
    sample = Drawing()
    sample.version = "1.3.0"
    #expect(try sample.select().compile(sample.deliveries, toolchain: tools(), reusing: cache).reusedDependencies.isEmpty)
}

@Test func sourceDeliveryRequiresExactMembership() throws {
    var sample = Drawing()
    let selected = try sample.select()
    let inputs = sample.deliveries
    let lib = inputs[1], app = inputs[0]
    func reject(_ files: [Delivery]) {
        #expect(throws: CompilerDiagnostic.self) { _ = try selected.compile(files, toolchain: tools()) }
    }
    reject([app])
    reject([app, app])
    reject([lib, app, lib])
    reject([app, .init(package: "wrong", revision: lib.revision, inputDigest: lib.inputDigest, sources: lib.sources)])
    for files in [Array(lib.sources.dropLast()), lib.sources + app.sources, lib.sources + [lib.sources[0]]] {
        reject([app, .init(package: lib.package, revision: lib.revision, inputDigest: lib.inputDigest, sources: files)])
    }
    reject([.init(package: app.package, revision: app.revision, inputDigest: app.inputDigest, sources: lib.sources),
            .init(package: lib.package, revision: lib.revision, inputDigest: lib.inputDigest, sources: app.sources)])
    sample.input = 42
    reject(sample.deliveries)
    sample.input = 1
    sample.revision = "new"
    reject(sample.deliveries)
    _ = try selected.compile(inputs, toolchain: tools())
}

@Test func sourceDependencyVisibility() throws {
    var sample = Drawing()
    let selected = try sample.select()
    let valid = try selected.compile(sample.deliveries, toolchain: tools())
    for (module, function) in [("Shade", "scale"), ("Pigment", "base")] {
        sample.canvas = "import \(module)\npublic func tone(_ x: Int32) -> Int32 { \(function)(x) }"
        #expect(throws: CompilerDiagnostic.self) {
            _ = try selected.compile(sample.deliveries, toolchain: tools(), reusing: valid.dependencies)
        }
    }
    // Package access is not yet implemented even inside the dependency.
    sample = Drawing()
    sample.pigment = "package func base(_ x: Int32) -> Int32 { x + 3 }"
    #expect(throws: CompilerDiagnostic.self) { _ = try selected.compile(sample.deliveries, toolchain: tools()) }
    sample = Drawing()
    sample.accent = "package func accent(_ x: Int32) -> Int32 { x - 1 }"
    #expect(throws: CompilerDiagnostic.self) { _ = try selected.compile(sample.deliveries, toolchain: tools()) }
}

@Test func sourceResolutionLimits() throws {
    var sample = Drawing()
    for version in ["1.2.0", "1.2.1", "1.99.99"] {
        sample.version = version
        _ = try sample.select()
    }
    for version in ["1.1.99", "2.0.0", "1.2.0-rc.1", "1.2.0+build", "01.2.0", "1.2", "1.2.2147483648"] {
        sample.version = version
        #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    }
    sample = Drawing()
    sample.rootText = sample.rootText.replacing("from:", with: "exact:")
    #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    sample.version = "1.2.0"
    _ = try sample.select()
    for location in ["http://example.invalid/ShadeKit.git", "https://example.invalid/../ShadeKit.git",
                     "https://a@b/ShadeKit.git", "https://example.invalid/ShadeKit.git?x",
                     "https://example.invalid/%61/ShadeKit.git", "https://example.invalid/Other/ShadeKit.git",
                     release + "/", "https://example.invalid/Packages/ShadeKit.GIT"] {
        sample.location = location
        #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    }
    sample = Drawing()
    let grant = try sample.grant()
    for libraries in [[], [grant, grant], [grant, grant, grant, grant]] {
        #expect(throws: CompilerDiagnostic.self) {
            _ = try Resolution(root: sample.root(), product: "Draw", libraries: libraries)
        }
    }
    sample.targets[1] = .init(name: "Shade", paths: [path("Shade")])
    #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    sample = Drawing()
    sample.roots.reverse()
    #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    sample = Drawing()
    sample.libraryText = sample.libraryText.replacing("6.2", with: "5.9")
    #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    sample.libraryText = Drawing().libraryText.replacing("\n])", with: "\n], swiftLanguageModes: [.v5])")
    #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    sample.libraryText = sample.libraryText.replacing(".v5", with: ".v6")
    _ = try sample.select()
    sample.rootText = sample.rootText.replacing("\n])", with: "\n], swiftLanguageModes: [.v5])")
    #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
}

@Test func sourceRequirementsAcrossPackages() throws {
    var sample = Drawing()
    sample.libraryText = sample.libraryText.replacing("], targets: [", with: """
        ], dependencies: [
            .package(url: "https://example.invalid/base.git", from: "1.2.0")
        ], targets: [
        """).replacing(#".target(name: "Pigment")"#,
                       with: #".target(name: "Pigment", dependencies: [.product(name: "Ink", package: "base")])"#)
    sample.targets[2] = .init(name: "Pigment", dependencies: ["Ink"], paths: [path("Pigment")])
    sample.rootText = sample.rootText.replacing("], dependencies: [", with: """
        ], dependencies: [
            .package(url: "https://example.invalid/base.git", exact: "1.0.0"),
        """)
    let text = header + """
        let package = Package(name: "Base", products: [.library(name: "Ink", targets: ["Ink"])],
            targets: [.target(name: "Ink")])
        """
    func resolve(_ source: String) throws -> Resolution {
        let base = try Source(identity: "base", revision: "1", inputDigest: digest(8),
                              manifest: .init(name: "Base/Package.swift", source: source),
                              manifestDigest: digest(9), paths: [path("Ink")])
        let grant = try Grant(package: base, location: "https://example.invalid/base.git",
                              version: "1.2.1", products: ["Ink": ["Ink"]],
                              targets: [.init(name: "Ink", paths: [path("Ink")])])
        return try Resolution(root: sample.root(), product: "Draw", libraries: [sample.grant(), grant])
    }
    do {
        _ = try resolve(text)
        Issue.record("incompatible versions")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.message.contains("studio requires base exactly 1.0.0"))
        #expect(issue.message.contains("shadekit requires base 1.2.0 or later"))
        #expect(issue.message.contains("selected version is 1.2.1"))
    }
    sample.rootText = sample.rootText.replacing("1.0.0", with: "1.2.1")
    let result = try resolve(text)
    #expect(result.modules.map(\.target.name) == ["Accent", "Ink", "Pigment", "Shade", "Canvas"])
    let cycle = text.replacing("targets: [.target", with: """
        dependencies: [.package(url: "https://example.invalid/Packages/ShadeKit.git", from: "1.2.0")],
        targets: [.target
        """)
    #expect(throws: CompilerDiagnostic.self) { _ = try resolve(cycle) }
    let alias = text.replacing("name: \"Ink\")", with: "name: \"Ink\", swiftSettings: [.define(\"X\")])")
    #expect(throws: CompilerDiagnostic.self) { _ = try resolve(alias) }
}

@Test func sourceGrantOwnershipAndRecovery() throws {
    let app = header + """
        let package = Package(name: "App", products: [.library(name: "A", targets: ["A"])],
            dependencies: [.package(url: "https://example.invalid/Kit.git", exact: "0.76.0")],
            targets: [.target(name: "A", dependencies: [.product(name: "B", package: "kit")], path: "Sources")])
        """
    let library = header + """
        let package = Package(name: "B", products: [.library(name: "B", targets: ["B"])],
            targets: [.target(name: "B", path: "Sources")])
        """
    let common = "Sources/Shared.swift"
    func input(_ id: String, _ manifest: String) throws -> Source {
        try Source(identity: id, revision: "1", inputDigest: digest(1),
                   manifest: .init(name: "Package.swift", source: manifest),
                   manifestDigest: digest(2), paths: [common])
    }
    let grant = try Grant(package: input("kit", library), location: "https://example.invalid/Kit.git",
                          version: "0.76.0", products: ["B": ["B"]],
                          targets: [.init(name: "B", paths: [common])])
    let root = try input("app", app)
    let selected = try Resolution(root: root, product: "A", libraries: [grant])
    #expect(selected.modules.map(\.target.paths) == [[common], [common]])
    func delivery(_ package: String, _ text: String) -> Delivery {
        .init(package: package, revision: "1", inputDigest: digest(1), sources: [.init(name: common, source: text)])
    }
    let a = delivery("app", "import B\npublic func apply(_ n: Int32) -> Int32 { twice(n) }")
    let b = delivery("kit", "public func twice(_ n: Int32) -> Int32 { n + n }")
    let original = try selected.compile([a,b], toolchain: tools())
    let invalid = delivery("kit", "public func twice(_ n: Int32) -> Int32 { unknown(n) }")
    #expect(throws: CompilerDiagnostic.self) {
        _ = try selected.compile([a,invalid], toolchain: tools(), reusing: original.dependencies)
    }
    let restored = try selected.compile([b,a], toolchain: tools(), reusing: original.dependencies)
    #expect(restored.reusedDependencies == ["B"])
    #expect(restored.bytes == original.bytes)
    let conflict = app.replacing(#""A""#, with: #""b""#)
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Resolution(root: input("app", conflict), product: "b", libraries: [grant])
    }
    let unused = app.replacing(#"dependencies: [.product(name: "B", package: "kit")], "#, with: "")
    let unusedRoot = try input("app", unused)
    let one = try Resolution(root: unusedRoot, product: "A", libraries: [])
    #expect(one.modules.map(\.package) == ["app"])
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Resolution(root: unusedRoot, product: "A", libraries: [grant])
    }
    // Local-only manifest callers must never lose the external edge.
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Session.Manifest(root.manifest, paths: root.paths)
    }
}

@Test func sourceGraphRefusesUnsupportedRequirementsBeforeSelection() throws {
    let original = Drawing()
    for change in [
        #"branch: "main""#, #"revision: "abc""#, #"exact: "0.1.0-dev""#,
        #"from: "-1.0.0""#, #"from: "1.2""#, #"exact: "1.2.3+build""#,
    ] {
        var sample = original
        sample.rootText = sample.rootText.replacing(#"from: "1.2.0""#, with: change)
        #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    }
    for (old, new) in [
        (release, "https://user@example.invalid/Packages/ShadeKit.git"),
        ("shadekit", "elsewhere"),
        ("Colors", "COLORS"),
        (#"package: "shadekit""#, #"package: "shadekit", moduleAliases: ["Accent":"A"]"#),
        (#".package(url:"#, #".package(url: "https://example.invalid/ShadeKit.git", from: "1.0.0"), .package(url:"#),
    ] {
        var sample = original
        sample.rootText = sample.rootText.replacing(old, with: new)
        #expect(throws: CompilerDiagnostic.self) { _ = try sample.select() }
    }
    let package = try original.root()
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Source(identity: package.identity, revision: "1", inputDigest: [],
                       manifest: package.manifest, manifestDigest: digest(2), paths: package.paths)
    }
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Source(identity: package.identity, revision: "1", inputDigest: digest(1),
                       manifest: .init(name: "Package.swift", source: String(repeating: " ", count: 65_537)),
                       manifestDigest: digest(2), paths: package.paths)
    }
}

private struct Toolbox {
    var manifest = header + """
        let package = Package(name: "Board", platforms: [.iOS(.v17)], products: [
            .executable(name: "Desk", targets: ["Preview"]),
            .executable(name: "Score", targets: ["Report"]),
            .executable(name: "Unrelated", targets: ["Other"])
        ], dependencies: [
            .package(url: "https://example.invalid/sdk/Moves.git", exact: "1.0.0")
        ], targets: [
            .executableTarget(name: "Report", dependencies: [.product(name: "Scoring", package: "moves")]),
            .executableTarget(name: "Preview", dependencies: [.product(name: "Scoring", package: "moves")]),
            .executableTarget(name: "Other"),
            .testTarget(name: "Checks", dependencies: ["Preview","Report"])
        ])
        """
    let library = header + """
        let package = Package(name: "Moves", products: [
            .library(name: "Scoring", targets: ["Rules"])
        ], targets: [.target(name: "Rules")])
        """
    let paths = ["Sources/Report/main.swift", "Sources/Preview/Entry.swift", "Sources/Preview/Board.swift",
                 "Sources/Other/main.swift", "Tests/Checks/Tests.swift", "Sources/Extra/File.swift"]
    func root() throws -> Source {
        try .init(identity: "board", revision: "v1", inputDigest: digest(3),
                  manifest: .init(name: "Package.swift", source: manifest), manifestDigest: digest(4),
                  paths: paths, withheldPaths: ["Editor.swift"])
    }
    func grant() throws -> Grant {
        let dependency = try Source(identity: "moves", revision: "v1", inputDigest: digest(1),
                                    manifest: .init(name: "Package.swift", source: library),
                                    manifestDigest: digest(2), paths: [path("Rules")])
        return try .init(package: dependency, location: "https://example.invalid/sdk/Moves.git", version: "1.0.0",
                         products: ["Scoring": ["Rules"]], targets: [.init(name: "Rules", paths: [path("Rules")])])
    }
}

@Test func resolvedExecutablesShareAnExternalLibrary() throws {
    let book = Toolbox()
    let grant = try book.grant()
    let rules = Delivery(package: "moves", revision: "v1", inputDigest: digest(1),
                         sources: [.init(name: path("Rules"), source: "public func advance(_ n: Int) -> Int { n * 2 + 3 }")])
    let command = Delivery(package: "board", revision: "v1", inputDigest: digest(3), sources: [
        .init(name: book.paths[0], source: "import Rules\nfunc score() -> Int { advance(1) }\nprint(score())")])
    let preview = Delivery(package: "board", revision: "v1", inputDigest: digest(3), sources: [
        .init(name: book.paths[1], source: """
            import SwiftUI
            @main struct BoardApp: App {
                var body: some Scene { WindowGroup { Board() } }
            }
            """),
        .init(name: book.paths[2], source: #"""
            import SwiftUI
            import Rules
            struct Board: View {
                @State private var points = 1
                var body: some View {
                    VStack {
                        Text("Points \(points)")
                        Button("Next") { points = advance(points) }
                    }
                }
            }
            """#)])
    let score = try Resolution(root: book.root(), product: "Score", kind: .command, libraries: [grant])
    let desk = try Resolution(root: book.root(), product: "Desk", kind: .snapshotView, libraries: [grant])
    #expect(score.modules.flatMap(\.target.paths) == [path("Rules"), book.paths[0]])
    #expect(desk.modules.flatMap(\.target.paths) == [path("Rules"), book.paths[2], book.paths[1]])
    let printed = try score.compile([command, rules], toolchain: tools())
    #expect(printed.modules.last?.exports == ["memory", "_start"])
    #expect(throws: CompilerDiagnostic.self) {
        _ = try desk.compile([command, rules], toolchain: tools(), reusing: printed.dependencies)
    }
    let live = try desk.compile([preview, rules], toolchain: tools(), reusing: printed.dependencies)
    #expect(live.reusedDependencies.isEmpty)
    #expect(live.modules.last?.exports == ["memory", "ftls_plan3", "ftls_action3_0"])
    #expect(try desk.compile([preview, rules], toolchain: tools()).bytes == live.bytes)
    #expect(try score.compile([rules, command], toolchain: tools(), reusing: live.dependencies).bytes == printed.bytes)
}

@Test func executableSelectionReadsOnlyReachablePackages() throws {
    let book = Toolbox()
    let root = try book.root()
    let one = try Resolution(root: root, product: "Unrelated", kind: .command, libraries: [])
    #expect(one.modules.map(\.package) == ["board"])
    #expect(one.modules.flatMap(\.target.paths) == [book.paths[3]])
    #expect(one.platforms.first?.major == 17)
    #expect(one.unassignedPaths == ["Editor.swift", "Sources/Extra/File.swift"])
    for name in ["Desk", "Score", "Checks"] {
        #expect(throws: CompilerDiagnostic.self) {
            _ = try Resolution(root: root, product: name, kind: .snapshotView, libraries: [])
        }
    }
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Resolution(root: root, product: "Score", kind: .library, libraries: [book.grant()])
    }
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Source(identity: "board", revision: "v1", inputDigest: digest(1), manifest: root.manifest,
                       manifestDigest: digest(2), paths: root.paths, withheldPaths: ["NotEditor.swift"])
    }
    var enclosing = book
    enclosing.manifest = book.manifest.replacing(#"name: "Other")"#, with: #"name: "Other", path: ".")"#)
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Resolution(root: enclosing.root(), product: "Unrelated", kind: .command, libraries: [])
    }
}

@Test func resolvedPackagesCannotSupplySDKModules() throws {
    let book = Toolbox()
    let root = try book.root()
    // The SDK check applies to the module, even when the vended
    // product has an unrelated name or a different output kind.
    for name in ["Foundation", "SwiftUI", "ShakerMedia", "shakermedia", "MapKit", "ShakerEditor", "Swift"] {
        let text = book.library.replacing("Rules", with: name)
        let library = try Source(identity: "moves", revision: "v1", inputDigest: digest(1),
                                 manifest: .init(name: "Moves/Package.swift", source: text),
                                 manifestDigest: digest(2), paths: [path(name)])
        let grant = try Grant(package: library, location: "https://example.invalid/sdk/Moves.git",
                              version: "1.0.0", products: ["Scoring": [name]],
                              targets: [.init(name: name, paths: [path(name)])])
        for (product, kind) in [("Score", Session.Product.Kind.command), ("Desk", .snapshotView)] {
            do {
                _ = try Resolution(root: root, product: product, kind: kind, libraries: [grant])
                Issue.record("selected a source module named \(name)")
            } catch let issue as CompilerDiagnostic {
                #expect(issue.file == "Moves/Package.swift")
                #expect(issue.line == 5)
                if name == "Swift" {
                    #expect(issue.message == "module name 'Swift' is reserved for the standard library")
                } else {
                    #expect(issue.message.contains("Stock SwiftPM accepts this module name"))
                    #expect(issue.message.contains("reserves '\(name)' for the SDK"))
                }
            }
        }
    }
    var sample = Drawing()
    sample.libraryText = sample.libraryText.replacing("Pigment", with: "ShakerMedia")
    do {
        _ = try sample.select()
        Issue.record("accepted a private SDK module")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.message.contains("reserves 'ShakerMedia' for the SDK"))
    }
    // Another package may name its product after an SDK library
    // without claiming the SDK module itself.
    var other = book
    other.manifest = book.manifest.replacing("Unrelated", with: "ShakerMedia")
    let ok = try Resolution(root: other.root(), product: "ShakerMedia", kind: .command, libraries: [])
    #expect(ok.modules.map(\.target.name) == ["Other"])
}
