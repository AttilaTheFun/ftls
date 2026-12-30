import FTLS
import Testing

private typealias Package = WasmPackageSession
private let scoreKit = Package.Product(package: "wasmpackage", name: "ScoreKit", target: "GameLogic")
private let arithmetic = """
    func helper(_ n: Int32) -> Int32 { n * 2 }
    public func add(_ n: Int32, by a: Int32) -> Int32 { helper(n) + a }
    """
private let gameplay = """
    import Arithmetic
    func helper(_ n: Int32) -> Int32 { n - 1 }
    public func score(_ n: Int32) -> Int32 { Arithmetic.add(n, by: helper(n)) }
    """

private func provider(_ text: String) -> SourceFile {
    SourceFile(name: "Sources/Arithmetic/Scale.swift", source: text)
}

private func client(_ text: String) -> SourceFile {
    SourceFile(name: "Sources/GameLogic/Score.swift", source: text)
}

private func session(_ source: String = arithmetic, caller: String = gameplay, optimize: Bool = true) throws -> Package {
    try Package(product: scoreKit, targets: [
        .init("GameLogic", dependencies: ["Arithmetic"], sources: [client(caller)]),
        .init("Arithmetic", sources: [provider(source)]),
    ], configuration: .init(optimize: optimize))
}

@Test func wasmPackageIncrementalEdits() throws {
    for optimize in [false, true] {
        var workspace = try session(optimize: optimize)
        let initial = try workspace.compile()
        #expect(initial.product == scoreKit)
        #expect(initial.modules.map(\.name) == ["Arithmetic", "GameLogic"])
        #expect(initial.modules.map(\.exports) == [["add"], ["score"]])
        #expect(initial.modules.map(\.metrics.filesParsed) == [1, 1])
        let reused = try workspace.compile()
        #expect(reused.bytes == initial.bytes)
        #expect(reused.modules.map(\.metrics.functionsReused) == [2, 2])
        let changed = arithmetic.replacing("* 2", with: "* 3")
        try workspace.update(provider(changed), in: "Arithmetic")
        let bodyEdit = try workspace.compile()
        #expect(bodyEdit.bytes != initial.bytes)
        #expect(bodyEdit.modules.map(\.metrics.filesParsed) == [1, 0])
        #expect(bodyEdit.modules.last?.metrics.functionsReused == 2)
        var fresh = try session(changed, optimize: optimize)
        #expect(try fresh.compile().bytes == bodyEdit.bytes)

        // Reorder the provider without changing its length or its public
        // signature. Calls in the unchanged consumer must move too.
        let reordered = changed.split(separator: "\n").reversed().joined(separator: "\n")
        try workspace.update(provider(reordered), in: "Arithmetic")
        let relocated = try workspace.compile()
        #expect(relocated.modules.last?.metrics.functionsReused == 0)
        var clean = try session(reordered, optimize: optimize)
        #expect(try clean.compile().bytes == relocated.bytes)

        for invalid in [reordered.replacing("by a", with: "plus a"),
                        reordered.replacing("Int32", with: "UInt32"),
                        reordered.replacing("public ", with: ""),
                        reordered.replacing("n * 3", with: "missing")] {
            try workspace.update(provider(invalid), in: "Arithmetic")
            do {
                _ = try workspace.compile()
                Issue.record("accepted invalid package edit")
            } catch let error as CompilerDiagnostic {
                #expect(error.file == (invalid.contains("missing") ? provider("").name : client("").name))
            }
            #expect(workspace.lastSuccessfulBuild?.bytes == relocated.bytes)
        }
        try workspace.update(provider(arithmetic), in: "Arithmetic")
        #expect(try workspace.compile().bytes == initial.bytes)
        try workspace.remove(provider("").name)
        #expect(throws: CompilerDiagnostic.self) { try workspace.compile() }
        #expect(workspace.lastSuccessfulBuild?.bytes == initial.bytes)
        try workspace.update(provider(arithmetic), in: "Arithmetic")
        #expect(try workspace.compile().bytes == initial.bytes)
    }
}

@Test func wasmPackageFileScopedImportsAndVisibility() throws {
    let helper = SourceFile(name: "Sources/GameLogic/Other.swift", source: "import Arithmetic")
    for call in ["Arithmetic.helper(n)", "helper(n)", "add(n, by: 1)", "Arithmetic.add(n, by: 1)"] {
        let text = (call.contains("helper") ? "import Arithmetic\n" : "") +
                   "public func score(_ n: Int32) -> Int32 { \(call) }"
        var workspace = try Package(product: scoreKit, targets: [
            .init("Arithmetic", sources: [provider(arithmetic)]),
            .init("GameLogic", dependencies: ["Arithmetic"], sources: [helper, client(text)]),
        ])
        do {
            _ = try workspace.compile()
            Issue.record("leaked import or internal declaration through \(call)")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == client("").name)
        }
        #expect(workspace.lastSuccessfulBuild == nil)
    }
}

@Test func wasmPackageDirectEdgesAndAmbiguity() throws {
    let body = "public func id(_ n: Int32) -> Int32 { n }"
    let a = Package.Target("A", sources: [.init(name: "A.swift", source: body)])
    let b = Package.Target("B", dependencies: ["A"], sources: [.init(name: "B.swift", source: body)])
    func build(_ dependencies: [String], _ text: String) throws -> Package.Build {
        let root = Package.Target("GameLogic", dependencies: dependencies, sources: [client(text)])
        var workspace = try Package(product: scoreKit, targets: [root, a, b])
        return try workspace.compile()
    }
    let qualified = "import A\nimport B\npublic func score() -> Int32 { A.id(B.id(2)) }"
    let result = try build(["B", "A"], qualified)
    #expect(result.modules.map(\.name) == ["A", "B", "GameLogic"])
    #expect(throws: CompilerDiagnostic.self) { try build(["B"], qualified) }
    #expect(throws: CompilerDiagnostic.self) { try build(["B", "A"], qualified.replacing("A.id", with: "id")) }
    let conditions = """
        #if SWIFT_PACKAGE && arch(wasm32) && os(WASI) && canImport(B) && !canImport(A)
        import B
        public func score() -> Int32 { id(3) }
        #else
        invalid
        #endif
        """
    _ = try build(["B"], conditions)
}

@Test func wasmPackageRefusesInvalidGraphsAndPaths() throws {
    let root = Package.Target("GameLogic", dependencies: ["Arithmetic"], sources: [client(gameplay)])
    let dependency = Package.Target("Arithmetic", sources: [provider(arithmetic)])
    func check(_ targets: [Package.Target]) throws {
        var project = try Package(product: scoreKit, targets: targets)
        _ = try project.compile()
    }
    for targets in [[root], [dependency], [root, dependency, dependency],
                    [root, .init("Arithmetic", dependencies: ["GameLogic"], sources: [provider(arithmetic)])],
                    [root, .init("Arithmetic", sources: [client("")])],
                    [root, .init("../bad", sources: [])],
                    [root, .init("Arithmetic", dependencies: ["A", "A"], sources: [])]] {
        #expect(throws: CompilerDiagnostic.self) { try check(targets) }
    }
    var project = try session()
    for path in ["/outside.swift", "../bad.swift", "Sources/../outside.swift", "a//b.swift",
                 "a/./b.swift", "C:/x.swift", "a\\b.swift", "bad\0.swift", "Package.swift", "file.c"] {
        #expect(throws: CompilerDiagnostic.self) {
            try project.update(.init(name: path, source: ""), in: "Arithmetic")
        }
    }
    #expect(throws: CompilerDiagnostic.self) { try project.update(client(""), in: "Arithmetic") }
    func configured(_ config: Configuration) throws {
        var project = try Package(product: scoreKit, targets: [root, dependency], configuration: config)
        _ = try project.compile()
    }
    #expect(throws: CompilerDiagnostic.self) { try configured(.init(wasmFuelPerCall: true)) }
    let batch = WasmEntryPoint("score", parameters: [.float], result: .float)
    #expect(throws: CompilerDiagnostic.self) { try configured(.init(wasmFloatBatch: batch)) }
}

@Test func wasmPackageUnsupportedInterfaces() throws {
    for text in [
        "public func f(_ n: Int32 = 1) -> Int32 { n }",
        "public func f() -> Int32 { 1 }\npublic func f(_ x: Int32) -> Int32 { x }",
        "struct P { var x: Int32 }\npublic func leak(_ p: P) -> Int32 { p.x }",
        "public struct P { var x: Int32 }",
        "import Foundation\npublic func math(_ x: Float) -> Float { sin(x) }",
        "private func f() -> Int32 { 1 }",
    ] {
        var project = try session(text, caller: "public func score() -> Int32 { 1 }")
        #expect(throws: CompilerDiagnostic.self) { try project.compile() }
    }
}

@Test func packageFileIdentity() throws {
    let twin = SourceFile(name: "Sources/Arithmetic/Nested/Scale.swift", source: arithmetic)
    func duplicate() throws {
        _ = try Package(product: scoreKit, targets: [
            .init("GameLogic", sources: [client(gameplay)]),
            .init("Arithmetic", sources: [provider(arithmetic), twin]),
        ])
    }
    #expect(throws: CompilerDiagnostic.self) { try duplicate() }
    var project = try session()
    let previous = try project.compile()
    #expect(throws: CompilerDiagnostic.self) { try project.update(twin, in: "Arithmetic") }
    #expect(try project.compile().bytes == previous.bytes)
    try project.remove(provider("").name)
    try project.update(twin, in: "Arithmetic")
    try project.update(SourceFile(name: "Sources/GameLogic/Scale.swift", source: "// distinct target"), in: "GameLogic")
    #expect(try project.compile().bytes == previous.bytes)
}
