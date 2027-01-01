import FTLS
import Testing

private typealias Package = WasmPackageSession
private typealias Target = Package.Selection.Target
private let one = Target(name: "Seed", paths: ["Seed.swift"])
private let model = Target(name: "Models", dependencies: ["Seed"], paths: ["Models.swift"])
private let render = Target(name: "Render", dependencies: ["Models"], paths: ["Render.swift"])
private let files: [SourceFile] = [
    .init(name: "Seed.swift", source: "public func biased(_ n: Int32) -> Int32 { n + 1 }"),
    .init(name: "Models.swift", source: "import Seed\npublic func ratio(_ n: Int32) -> Int32 { biased(n) * 2 }"),
    .init(name: "Render.swift", source: "import Models\npublic func expose(_ n: Int32) -> Int32 { ratio(n) - 3 }"),
]

private func library(_ names: [String]) throws -> Package.Product {
    try .init(package: "palette", name: "Library", libraryTargets: names)
}

private func manifest(_ roots: String, _ extra: String = "") throws -> Package.Manifest {
    let code = """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(
            name: "Palette",
            products: [.library(name: "Library", targets: [\(roots)])\(extra)],
            targets: [
                .target(name: "Seed", path: ".", sources: ["Seed.swift"]),
                .target(name: "Models", dependencies: ["Seed"], path: ".", sources: ["Models.swift"]),
                .target(name: "Render", dependencies: ["Models"], path: ".", sources: ["Render.swift"]),
                .testTarget(name: "Checks", path: ".", sources: ["Tests.swift"]),
            ]
        )
        """
    return try Package.Manifest(.init(name: "Package.swift", source: code), paths: files.map(\.name) + ["Tests.swift"])
}

@Test func libraryRootsAndGrants() throws {
    let description = try manifest(#""Render", "Models""#, #", .library(name: "Solo", targets: ["Render"])"#)
    let roots = ["Render", "Models"]
    let graph = [one, model, render]
    #expect(description.products[0].roots == roots)
    #expect(description.products[1].roots == ["Render"])
    let a = try description.selection(package: "palette", product: "Library", kind: .library)
    #expect(a.product.target == "Render")
    #expect(a.product.roots == roots)
    #expect(a.targets == graph)
    let host = try Package.Selection(product: library(roots), targets: graph)
    #expect(host == a)
    for names in [["Render"], ["Models", "Render"], ["Seed", "Render"]] {
        let other = try Package.Selection(product: library(names), targets: graph)
        #expect(other != a)
        #expect(throws: CompilerDiagnostic.self) { _ = try a.makeSession(sources: files, matching: other) }
    }
    var pair = try a.makeSession(sources: files.reversed(), matching: host)
    let first = try pair.compile()
    #expect(first.modules.map(\.name) == ["Seed","Models","Render"])
    let short = try description.selection(package: "palette", product: "Solo", kind: .library)
    var single = try short.makeSession(sources: files)
    let bytes = try single.compile().bytes
    #expect(bytes != first.bytes)
    let legacy = try Package.Selection(product: .init(package: "palette", name: "Solo", target: "Render"),
                                       targets: graph)
    #expect(short == legacy)
    var prior = try legacy.makeSession(sources: files)
    #expect(try prior.compile().bytes == bytes)
}

@Test func rootSymbolsAndRecovery() throws {
    let second = Target(name: "Render", dependencies: ["Seed"], paths: ["Render.swift"])
    let pair = try Package.Selection(product: library(["Render","Models"]), targets: [one,second,model])
    var input = files
    let source = "import Seed\npublic func expose(_ v: Int32) -> Int32 { biased(v) - 3 }"
    input[2] = .init(name: "Render.swift", source: source)
    var session = try pair.makeSession(sources: input)
    let image = try session.compile()
    #expect(image.modules.map(\.name) == ["Seed","Render","Models"])
    try session.update(.init(name: "Render.swift", source: "public func ratio() -> Int32 { 42 }"), in: "Render")
    do {
        _ = try session.compile()
        Issue.record("duplicate export")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("FTLS cannot export 'ratio'"))
        #expect(error.message.contains("'Models'") && error.message.contains("'Render'"))
    }
    #expect(session.lastSuccessfulBuild?.bytes == image.bytes)
    for text in ["import Models\npublic func expose() -> Int32 { ratio(3) }",
                 "public func expose() -> Int32 { ratio(3) }", "func local() -> Int32 { 1 }"] {
        try session.update(.init(name: "Render.swift", source: text), in: "Render")
        #expect(throws: CompilerDiagnostic.self) { _ = try session.compile() }
        #expect(session.lastSuccessfulBuild?.bytes == image.bytes)
    }
    try session.update(input[2], in: "Render")
    #expect(try session.compile().bytes == image.bytes)
}

@Test func cachedRootChangesVisibility() throws {
    let digests = try Package.ToolchainDigests(compiler: Array(repeating: 1, count: 32),
                                               runtime: Array(repeating: 2, count: 32))
    let pair = try Package.Selection(product: library(["Models","Render"]), targets: [one,model,render])
    let solo = try Package.Selection(product: library(["Render"]), targets: pair.targets)
    var first = try pair.makeSession(sources: files, toolchain: digests)
    let two = try first.compile()
    var second = try solo.makeSession(sources: files, toolchain: digests, reusing: two.dependencies)
    let one = try second.compile()
    #expect(one.reusedDependencies == ["Seed","Models"])
    #expect(one.bytes != two.bytes)
    var cold = try solo.makeSession(sources: files)
    #expect(try cold.compile().bytes == one.bytes)
    var third = try pair.makeSession(sources: files, toolchain: digests, reusing: one.dependencies)
    let both = try third.compile()
    #expect(both.reusedDependencies == ["Seed"])
    #expect(both.bytes == two.bytes)
}

@Test func invalidRootListsAndClosures() throws {
    for names in [[], ["Models","models"], ["Seed","Seed"], ["bad/path"], (1...9).map { "T\($0)" }] {
        #expect(throws: CompilerDiagnostic.self) { try library(names) }
    }
    for list in ["", #""Seed","Seed""#, #""Render","Checks""#, #""Models","Missing""#] {
        #expect(throws: CompilerDiagnostic.self) { try manifest(list) }
    }
    for graph in [[one,model], [one,render,model],
                  [one,model,render,Target(name: "Extra", paths: ["Extra.swift"])]] {
        #expect(throws: CompilerDiagnostic.self) {
            try Package.Selection(product: library(["Render","Models"]), targets: graph)
        }
    }
    let targets = [Package.Target("Seed", sources: [files[0]]),
                   Package.Target("Other", dependencies: ["Other"], sources: [])]
    #expect(throws: CompilerDiagnostic.self) {
        _ = try Package(product: library(["Seed","Missing"]), targets: Array(targets.prefix(1)))
    }
    #expect(throws: CompilerDiagnostic.self) { _ = try Package(product: library(["Seed"]), targets: targets) }
}
