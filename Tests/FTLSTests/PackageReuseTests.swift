import FTLS
import Testing

private typealias Package = WasmPackageSession
private typealias Cache = Package.DependencyCache
private typealias Digests = Package.ToolchainDigests

private func tools(_ compiler: UInt8 = 1, _ runtime: UInt8 = 2) throws -> Digests {
    try Digests(compiler: Array(repeating: compiler, count: 32), runtime: Array(repeating: runtime, count: 32))
}

private struct Project: Sendable {
    var identity = "game"
    var base = "public func twice(_ n: Int) -> Int { n * 2 }"
    var scores = "import Base\npublic func score(_ n: Int) -> Int { twice(n) + 1 }"
    var source = "import Scores\npublic func next(_ n: Int) -> Int { score(n) }"
    var root = "import Rules\npublic func answer(_ n: Int) -> Int { next(n) }"
    var path = "Sources/Base/Math.swift"
    var direct = false
    var kind = Package.Product.Kind.library
    var product = "Results"

    var files: [SourceFile] {
        [
            .init(name: path, source: base),
            .init(name: "Sources/Scores/Increment.swift", source: scores),
            .init(name: "Sources/Rules/Step.swift", source: source),
            .init(name: "Sources/App/" + (kind == .command ? "main.swift" : "Run.swift"), source: root),
        ]
    }

    func selection() throws -> Package.Selection {
        let sources = files
        return try Package.Selection(
            product: .init(package: identity, name: product, target: "App", kind: kind),
            targets: [
                .init(name: "Base", paths: [path]),
                .init(name: "Scores", dependencies: ["Base"], paths: [sources[1].name]),
                .init(name: "Rules", dependencies: direct ? ["Base","Scores"] : ["Scores"], paths: [sources[2].name]),
                .init(name: "App", dependencies: ["Rules"], paths: [sources[3].name]),
            ])
    }

    func build(_ cache: Cache? = nil, with configuration: Configuration = .init(),
               identity: Digests? = nil) throws -> Package.Build {
        let pick = try selection()
        var session = try pick.makeSession(sources: files.reversed(), matching: pick, configuration: configuration,
                                           toolchain: identity ?? tools(), reusing: cache)
        return try session.compile()
    }

    @discardableResult
    func check(_ cache: Cache, _ hits: [String], with configuration: Configuration = .init(),
               identity: Digests? = nil) throws -> Package.Build {
        let warm = try build(cache, with: configuration, identity: identity)
        var fresh = try selection().makeSession(sources: files, configuration: configuration)
        let cold = try fresh.compile()
        #expect(cold.dependencies == nil)
        #expect(warm.dependencies != nil)
        #expect(warm.bytes == cold.bytes)
        #expect(warm.commandStatusOffset == cold.commandStatusOffset)
        #expect(warm.reusedDependencies == hits)
        for module in warm.modules {
            let reused = hits.contains(module.name)
            #expect(module.metrics.filesParsed == (reused ? 0 : 1))
            #expect(module.metrics.functionsReused == (reused ? module.metrics.functions : 0))
        }
        return warm
    }
}

private let libraries = ["Base", "Scores", "Rules"]

@Test func reusableLibraryContentAndEdges() throws {
    let project = Project()
    let original = try project.build()
    let cache = try #require(original.dependencies)
    var second = project
    second.product = "ScoreSheet"
    second.root = second.root.replacing("next(n)", with: "next(n) + 2")
    let linked = try second.check(cache, libraries)
    #expect(linked.bytes != original.bytes)

    second.direct = true
    try second.check(cache, ["Base","Scores"])
    second.scores += "\n// update"
    try second.check(cache, ["Base"])
    second.base = "public func earlier() -> Int { -1 }\n" + second.base
    try second.check(cache, [])

    second = project
    second.path = "Sources/Base/Helpers.swift"
    try second.check(cache, [])
    second = project
    second.identity = "other-project"
    try second.check(cache, [])

    second = project
    second.scores += "\n// \u{e9}"
    let marked = try #require(try second.build().dependencies)
    let composed = second.scores
    second.scores = project.scores + "\n// e\u{301}"
    #expect(composed == second.scores)
    try second.check(marked, ["Base"])
    try project.check(cache, libraries)
}

@Test func reusableLibraryInputs() throws {
    let project = Project()
    let cache = try #require(try project.build().dependencies)
    for change in [try tools(9,2), try tools(1,9)] {
        try project.check(cache, [], identity: change)
    }
    for change: Configuration in [
        .init(typeChecking: .fast), .init(optimize: false), .init(inferenceLimit: 7),
        .init(wasmFuel: 100), .init(wasmFuel: 100, wasmFuelPerCall: true),
    ] {
        try project.check(cache, [], with: change)
    }
    let fuel = try #require(try project.build(with: .init(wasmFuel: 100)).dependencies)
    try project.check(fuel, [], with: .init(wasmFuel: 100, wasmFuelPerCall: true))
    #expect(throws: CompilerDiagnostic.self) { _ = try Digests(compiler: [1], runtime: [2]) }
    let pick = try project.selection()
    var other = project
    other.direct = true
    #expect(throws: CompilerDiagnostic.self) {
        _ = try pick.makeSession(sources: project.files, matching: other.selection(), toolchain: tools(), reusing: cache)
    }
    #expect(throws: CompilerDiagnostic.self) {
        _ = try pick.makeSession(sources: Array(project.files.dropFirst()), toolchain: tools(), reusing: cache)
    }
}

@Test func reusableLibraryRelocations() throws {
    var command = Project(kind: .command)
    command.root = "import Rules\nprint(next(3))"
    let first = try command.build()
    let cache = try #require(first.dependencies)
    command.root = "import Rules\nprint(next(7))"
    try command.check(cache, libraries)
    command.root = "import Rules\nif let line = readLine() { print(next(9)) }"
    try command.check(cache, [])
    command.root = "import Rules"
    let quiet = try command.check(cache, [])
    let muted = try #require(quiet.dependencies)
    command.root += "\nprint(next(3))"
    let restored = try command.check(muted, [])
    #expect(restored.bytes == first.bytes)

    // The snapshot helpers have stricter signatures than scalar library
    // exports, even when first, paths, types and fuel are otherwise equal.
    var page = Project(kind: .snapshotView)
    page.root = #"""
        import SwiftUI
        import Rules
        @main struct Demo: App { var body: some Scene { WindowGroup { Counter() } } }
        struct Counter: View {
            @State private var count = 0
            var body: some View {
                VStack {
                    Text("Count \(count)")
                    Button("Up") { count = next(count) }
                }
            }
        }
        """#
    let rendered = try page.check(muted, [])
    let previous = try #require(rendered.dependencies)
    page.product = "Preview"
    page.root = page.root.replacing("Up", with: "Tap")
    let changed = try page.check(previous, libraries)
    #expect(changed.bytes != rendered.bytes)
    page.scores = page.scores.replacing("+ 1", with: "+ 3")
    let newRules = try page.check(previous, ["Base"])
    #expect(newRules.bytes != changed.bytes)
    page.scores = "public func first() -> Int { 55 }\n" + page.scores
    try page.check(previous, ["Base"])
}

@Test func reusableLibraryFailedEdits() throws {
    let project = Project()
    let cache = try #require(try project.build().dependencies)
    let selection = try project.selection()
    var editing = try selection.makeSession(sources: project.files, toolchain: tools(), reusing: cache)
    let good = try editing.compile()
    #expect(good.reusedDependencies == libraries)
    let second = try editing.compile()
    #expect(second.reusedDependencies.isEmpty)
    #expect(second.modules.allSatisfy { $0.metrics.filesParsed == 0 })

    var edited = project
    edited.scores = edited.scores.replacing("+ 1", with: "+ 8")
    try editing.update(edited.files[1], in: "Scores")
    let after = try editing.compile()
    #expect(after.bytes != good.bytes)
    #expect(after.bytes == (try edited.build()).bytes)
    var broken = edited
    broken.scores = "public func score(label n: Int) -> Int { n }"
    try editing.update(broken.files[1], in: "Scores")
    #expect(throws: CompilerDiagnostic.self) { try editing.compile() }
    #expect(editing.lastSuccessfulBuild?.bytes == after.bytes)
    func diagnostic(_ candidate: Cache?) throws -> CompilerDiagnostic? {
        do { _ = try broken.build(candidate); return nil }
        catch let issue as CompilerDiagnostic { return issue }
    }
    let warm = try #require(try diagnostic(cache))
    let cold = try #require(try diagnostic(nil))
    #expect(warm.file == cold.file && warm.line == cold.line && warm.column == cold.column)
    #expect(warm.offset == cold.offset && warm.message == cold.message)
    #expect(warm.file == project.files[2].name)
    try editing.update(project.files[1], in: "Scores")
    #expect(try editing.compile().bytes == good.bytes)
    try project.check(cache, libraries)
    try edited.check(try #require(after.dependencies), libraries)
}

@Test func reusableLibraryCancellation() async throws {
    let seed = Project()
    let cache = try #require(try seed.build().dependencies)
    let cancelled = Task {
        var session = try seed.selection().makeSession(sources: seed.files, toolchain: tools(), reusing: cache)
        withUnsafeCurrentTask { $0?.cancel() }
        #expect(throws: CancellationError.self) { try session.compile() }
        #expect(session.lastSuccessfulBuild == nil)
    }
    try await cancelled.value
    try seed.check(cache, libraries)
}
