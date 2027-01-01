import FTLS
import Testing

private typealias Pick = WasmPackageSession.Selection
private typealias Module = Pick.Target
private let base = Module(name: "Base", paths: ["Sources/Base/Rules.swift"])
private let scoring = Module(name: "Scoring", dependencies: ["Base"], paths: ["Sources/Scoring/Points.swift"])
private let banner = "Sources/Run/Banner.swift"
private let entry = "Sources/Run/Entry.swift"

private func run(_ dependencies: [String], paths: [String] = [entry, banner]) -> Module {
    .init(name: "Run", dependencies: dependencies, paths: paths)
}

private func selection(direct: Bool = false, paths: [String] = [entry, banner]) throws -> Pick {
    try Pick(product: .init(package: "tools", name: "Report", target: "Run"), targets: [
        base, scoring, run(direct ? ["Scoring", "Base"] : ["Scoring"], paths: paths),
    ])
}

private func source(_ path: String, _ text: String) -> SourceFile { .init(name: path, source: text) }
private let inputs = [
    source(entry, "import Scoring\npublic func show(_ x: Int32) -> Int32 { points(x) }"),
    source(base.paths[0], "public func bonus(_ x: Int32) -> Int32 { x * 3 }"),
    source(banner, "public func extra(_ x: Int32) -> Int32 { x - 2 }"),
    source(scoring.paths[0], "import Base\npublic func points(_ x: Int32) -> Int32 { bonus(x) + 1 }"),
]

@Test func selectedDirectEdges() throws {
    let a = try selection()
    let b = try selection(direct: true)
    #expect(a.product.name == "Report")
    #expect(a.product.target == "Run")
    #expect(a.targets.map(\.name) == ["Base", "Scoring", "Run"])
    #expect(a.targets.map(\.paths) == b.targets.map(\.paths))
    #expect(a.targets.last?.paths == [banner, entry])
    #expect(a != b)
    #expect(try selection(paths: [banner, entry]) == a)
    #expect(throws: CompilerDiagnostic.self) { _ = try a.makeSession(sources: inputs, matching: b) }
    #expect(throws: CompilerDiagnostic.self) { _ = try b.makeSession(sources: inputs, matching: a) }
    var first = try a.makeSession(sources: inputs, matching: a)
    var reordered = try a.makeSession(sources: Array(inputs.reversed()))
    let original = try first.compile().bytes
    #expect(try reordered.compile().bytes == original)
    let edit = source(entry, "import Base\npublic func show(_ x: Int32) -> Int32 { bonus(x) }")
    try first.update(edit, in: "Run")
    do {
        _ = try first.compile()
        Issue.record("a transitive import compiled")
    } catch let why as CompilerDiagnostic {
        #expect(why.file == entry)
        #expect(why.line == 1)
        #expect(why.message.contains("Base"))
    }
    #expect(first.lastSuccessfulBuild?.bytes == original)
    var direct = try b.makeSession(sources: inputs)
    try direct.update(edit, in: "Run")
    #expect(try direct.compile().bytes != original)
    try first.update(inputs[0], in: "Run")
    #expect(try first.compile().bytes == original)
}

@Test func selectedApplicationFiles() throws {
    let root = "Game2048", app = "Sources/Game2048/App.swift", screen = "Sources/Game2048/Screen.swift"
    let product = WasmPackageSession.Product(package: "examples", name: "2048", target: root, kind: .snapshotView)
    let pick = try Pick(product: product, targets: [.init(name: root, paths: [screen, app])])
    let other = try Pick(product: .init(package: "examples", name: "2048", target: root), targets: pick.targets)
    #expect(pick != other)
    let sources = [
        source(screen, "import SwiftUI\nstruct Panel: View { var body: some View { Text(\"Tiles\") } }"),
        source(app, """
            import SwiftUI
            @main struct Demo: App { var body: some Scene { WindowGroup { Panel() } } }
            """),
    ]
    var chosen = try pick.makeSession(sources: sources)
    var expected = try WasmPackageSession(product: product, targets: [
        .init(root, sources: Array(sources.reversed())),
    ])
    let result = try chosen.compile()
    #expect(result.product == product)
    #expect(try expected.compile().bytes == result.bytes)
    #expect(throws: CompilerDiagnostic.self) { _ = try pick.makeSession(sources: sources, matching: other) }
}

@Test func selectionRefusesUnresolvedTargets() throws {
    let choices: [[Module]] = [
        [], [base], [base, run([])], [run(["Run"])], [run(["Missing"])],
        [scoring, base, run(["Scoring"])], [base, run(["Base", "Base"])],
        [base, base, run(["Base"])], [.init(name: "A", dependencies: ["Run"], paths: ["A.swift"]), run(["A"])],
        [base, .init(name: "base", paths: ["B.swift"]), run(["Base", "base"])],
        [base, .init(name: "Second", paths: ["B.swift"]), run(["Second", "Base"])],
        [.init(name: "K", paths: ["K.swift"]), run(["\u{212a}"])],
        [.init(name: "Swift", paths: ["Builtin.swift"]), run(["Swift"])],
        [run([], paths: [])],
    ]
    for targets in choices {
        #expect(throws: CompilerDiagnostic.self) { try Pick.checkedTargets(targets, root: "Run") }
    }
    let app = WasmPackageSession.Product(package: "x", name: "Run", target: "SwiftUI", kind: .snapshotView)
    #expect(throws: CompilerDiagnostic.self) { try Pick(product: app, targets: [.init(name: "SwiftUI", paths: [entry])]) }
    let many = (0..<9).map { i in
        Module(name: "M\(i)", dependencies: i == 0 ? [] : ["M\(i-1)"], paths: ["M\(i).swift"])
    }
    #expect(try Pick.checkedTargets(Array(many.prefix(8)), root: "M7").count == 8)
    #expect(throws: CompilerDiagnostic.self) { try Pick.checkedTargets(many, root: "M8") }
}

@Test func selectionRefusesAliasedPaths() throws {
    for path in ["", ".", ".swift", "bad", ".hidden/One.swift", "a//file.swift", "a/./file.swift",
                 "../escape.swift", "a/b/../file.swift", "a/..\u{301}/x.swift", "/a.swift", "C:/x.swift",
                 "a\\x.swift", "a%2Fx.swift", "a\nb.swift", "a\0b.swift", "sub/package.swift",
                 "A.swift/", String(repeating: "a/", count: 32) + "A.swift",
                 String(repeating: "b", count: 250) + ".swift"] {
        #expect(throws: CompilerDiagnostic.self) { try selection(paths: [path]) }
    }
    let aliases = [
        [entry, entry], [entry, "Sources/Run/entry.swift"], [entry, "sources/More.swift"],
        [entry, "Sources/Other/Entry.swift"], ["A.swift", "A.swift/B.swift"], ["a.swift/b.swift", "A.swift"],
        [base.paths[0]], ["Sources/Base/rules.swift"], ["a/Ä.swift", "a/A\u{308}.swift"],
        ["É/A.swift", "e\u{301}/B.swift"], ["Straße/F.swift", "STRASSE/G.swift"],
        ["ι\u{345}\u{308}/A.swift", "ι\u{308}\u{345}/B.swift"],
        ["ι\u{345}\u{308}.swift", "ι\u{308}\u{345}.swift"],
        ["A/ι\u{345}\u{308}.swift", "B/ι\u{308}\u{345}.swift"],
    ]
    for paths in aliases {
        #expect(throws: CompilerDiagnostic.self) { try selection(paths: paths) }
    }
    let max = (0..<64).map { "Src/File\($0).swift" }
    #expect(try Pick.checkedTargets([run([], paths: max)], root: "Run").count == 1)
    #expect(throws: CompilerDiagnostic.self) {
        try Pick.checkedTargets([run([], paths: max + [entry])], root: "Run")
    }
}

@Test func selectionPreservesPathSpellingAndMembership() throws {
    let nfc = "Sources/Run/Café.swift", nfd = "Sources/Run/Cafe\u{301}.swift"
    let pick = try selection(paths: [entry, nfc])
    #expect(pick != (try selection(paths: [entry, nfd])))
    var files = inputs
    files[2] = source(nfc, inputs[2].source)
    var other = files
    other[2] = source(nfd, inputs[2].source)
    for mismatch in [other, inputs, files + [inputs[2]], Array(files.dropFirst()),
                     [files[1], files[1], files[2], files[3]]] {
        #expect(throws: CompilerDiagnostic.self) { _ = try pick.makeSession(sources: mismatch) }
    }
    var session = try pick.makeSession(sources: files)
    let original = try session.compile().bytes
    #expect(throws: CompilerDiagnostic.self) { try session.update(other[2], in: "Run") }
    #expect(throws: CompilerDiagnostic.self) { try session.update(inputs[2], in: "Run") }
    #expect(throws: CompilerDiagnostic.self) { try session.update(files[2], in: "Base") }
    #expect(throws: CompilerDiagnostic.self) { try session.remove(nfc) }
    #expect(try session.compile().bytes == original)
}

@Test func selectionCountsAllSourceBytesIncludingEdits() throws {
    let pick = try selection()
    let rest = inputs.enumerated().reduce(0) { $0 + ($1.offset == 2 ? 0 : $1.element.source.utf8.count) }
    let limit = 131_072 - rest
    var files = inputs
    let full = "//é" + String(repeating: "a", count: limit - 4)
    let overflow = source(banner, full + "b")
    #expect(full.utf8.count == limit)
    files[2] = overflow
    #expect(throws: CompilerDiagnostic.self) { _ = try pick.makeSession(sources: files) }
    files[2] = source(banner, full)
    var session = try pick.makeSession(sources: files)
    #expect(throws: CompilerDiagnostic.self) { try session.update(overflow, in: "Run") }
    #expect(throws: CompilerDiagnostic.self) {
        try session.update(source(base.paths[0], inputs[1].source + " "), in: "Base")
    }
    try session.update(inputs[2], in: "Run")
    try session.update(source(base.paths[0], inputs[1].source + " "), in: "Base")
    #expect(throws: CompilerDiagnostic.self) { try session.update(files[2], in: "Run") }
    _ = try session.compile()
}
