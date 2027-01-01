import Foundation
import FTLS
import Testing

private typealias LocalManifest = WasmPackageSession.Manifest
private let manifestText = """
    // swift-tools-version: 6.2
    import PackageDescription

    let package = Package(
        name: "Board",
        products: [
            .executable(name: "2048", targets: ["Game"]),
            .library(name: "ScoreKit", targets: ["Score"]),
        ],
        targets: [
            .executableTarget(name: "Game", dependencies: ["Score", "Base"]),
            .target(name: "Score", dependencies: ["Base"]), // diamond
            .target(name: "Base"),
            .testTarget(name: "Specs", dependencies: ["Score"]),
        ]
    )
    """
private let manifestPaths = [
    "Tests/Specs/Checks.swift", "Sources/Game/View.swift", "Sources/Score/Logic+Bonus.swift",
    "Sources/Base/Math/Number.swift", "Sources/Game/App.swift",
]

private func readPackage(_ text: String = manifestText, paths: [String] = manifestPaths) throws -> LocalManifest {
    try LocalManifest(.init(name: "Example/Package.swift", source: text), paths: paths)
}

private func refusal(_ text: String, paths: [String] = manifestPaths, line: Int? = nil,
                     _ message: String = "") {
    do {
        _ = try readPackage(text, paths: paths)
        Issue.record("accepted unsupported package")
    } catch let error as CompilerDiagnostic {
        #expect(error.file == "Example/Package.swift")
        #expect(error.offset <= text.utf8.count)
        if let line { #expect(error.line == line) }
        if !message.isEmpty { #expect(error.message.contains(message)) }
    } catch { Issue.record("unexpected error \(error)") }
}

@Test func literalProductClosures() throws {
    let parsed = try readPackage()
    #expect(parsed.name == "Board")
    #expect(parsed.products.map(\.name) == ["2048", "ScoreKit"])
    let game = try parsed.selection(package: "local", product: "2048", kind: .snapshotView)
    #expect(game.product.package == "local")
    #expect(game.product.target == "Game")
    #expect(game.targets.map(\.name) == ["Base", "Score", "Game"])
    #expect(game.targets[2].dependencies == ["Score", "Base"])
    #expect(game.targets[2].paths == ["Sources/Game/App.swift", "Sources/Game/View.swift"])
    let crlf = manifestText.replacingOccurrences(of: "\n", with: "\r\n")
    let again = try readPackage(crlf, paths: manifestPaths.reversed())
    #expect(try again.selection(package: "local", product: "2048", kind: .snapshotView) == game)

    for (product, kind) in [("2048", WasmPackageSession.Product.Kind.library),
                            ("ScoreKit", .snapshotView), ("Game", .snapshotView), ("scorekit", .library)] {
        #expect(throws: CompilerDiagnostic.self) {
            _ = try parsed.selection(package: "local", product: product, kind: kind)
        }
    }
}

@Test func bindLiteralProduct() throws {
    let parsed = try readPackage()
    let score = try parsed.selection(package: "local", product: "ScoreKit", kind: .library)
    #expect(score.targets.map(\.name) == ["Base", "Score"])
    let files = [
        SourceFile(name: manifestPaths[2], source: "import Base\npublic func score(_ x: Int32) -> Int32 { twice(x) }"),
        SourceFile(name: manifestPaths[3], source: "public func twice(_ x: Int32) -> Int32 { x * 2 }"),
    ]
    var session = try score.makeSession(sources: files)
    let build = try session.compile()
    #expect(build.modules.map(\.name) == ["Base", "Score"])
    #expect(build.bytes.starts(with: [0, 97, 115, 109]))
    #expect(throws: CompilerDiagnostic.self) {
        _ = try score.makeSession(sources: files + [.init(name: manifestPaths[0], source: "")])
    }
}

@Test func noManifestExecution() {
    for (needle, replacement, line) in [
        ("6.2", "6.3", 1), ("import PackageDescription", "importPackageDescription", 2),
        ("import PackageDescription", "import PackageDescription let x = 1", 2),
        ("let package =", "let package=", 4), ("let package", "var package", 4),
        ("let package", "#if os(Linux)\nlet package", 4),
        ("let package", "let name = \"Board\"\nlet package", 4),
        ("\"Board\"", "name", 5), ("\"Board\"", "\"Bo\" + \"ard\"", 5),
        ("\"Board\"", "\"Bo\\(2)\"", 5), ("\"Board\"", "\"Bo\\u{61}rd\"", 5),
        ("products:", "platforms: [.iOS(.v18)], products:", 6),
        ("products:", "dependencies: [.package(path: \"../D\")], products:", 6),
        (".executable(", ".executable\n(", 7), ("[\"Game\"]", "[\"Game\", \"Base\"]", 7),
        ("\"Score\", \"Base\"", ".target(name: \"Score\", condition: .when(platforms: [.iOS]))", 11),
        ("// diamond", "/* hidden */", 12), ("// diamond", "// hide\rlet hidden = 1", 12),
        ("name: \"Specs\"", "name: \"Specs\", path: \"Elsewhere\"", 14),
        ("name: \"Specs\"", "name: \"Specs\", resources: []", 14),
    ] {
        refusal(manifestText.replacingOccurrences(of: needle, with: replacement), line: line)
    }
    refusal(manifestText + "\nprint(package)", line: 17)
    refusal(manifestText + "\n#if os(macOS)\n#endif", line: 17)
    refusal(manifestText.replacingOccurrences(of: "products:", with: "platforms: [], products:"),
            line: 6, "unsupported argument 'platforms'")
}

@Test func checkEvenUnselectedDeclarations() {
    for (needle, replacement) in [
        ("\"Board\"", "\"\""), ("\"2048\"", "\"scoreKIT\""), ("[\"Game\"]", "[\"Score\"]"),
        (".library(", ".executable("), ("\"Score\", \"Base\"", "\"Base\", \"Base\""),
        ("\"Score\", \"Base\"", "\"Score\", \"Specs\""),
        (".target(name: \"Base\")", ".target(name: \"Base\", dependencies: [\"Score\"])"),
        ("\"Specs\"", "\"sCOre\""), ("\"Specs\"", "\"Not-A-Module\""),
        ("[\"Score\"]),\n    ]", "[\"Missing\"]),\n    ]"),
        ("[\"Score\"]),\n    ]", "[\"Game\"]),\n    ]"),
        (".testTarget(", ".executableTarget("),
    ] {
        let text = manifestText.replacingOccurrences(of: needle, with: replacement)
        #expect(text != manifestText)
        refusal(text)
    }
    refusal(manifestText, paths: Array(manifestPaths.dropFirst()), line: 14)
    refusal(manifestText, paths: manifestPaths.filter { !$0.hasPrefix("Sources/Base/") }, line: 13)
    refusal(manifestText.replacingOccurrences(of: "[\"Base\"]", with: "[\"Base\", \"Base\"]"),
            line: 12, "duplicate dependency")
    for extra in ["Sources/Score/main.swift", "Sources/Extra/File.swift", "Sources/Base/Folder.docc/Extra.swift",
                  "Sources/Score/Hidden/logic+bonus.swift", "Sources/Game/../View.swift", "Tests/Base/File.swift",
                  "Sources/Score/Package.swift", "Sources/Score/.private.swift", "Sources/Base/Rules.m"] {
        refusal(manifestText, paths: manifestPaths + [extra])
    }
}

@Test func literalPackageLimits() throws {
    let limit = manifestText + String(repeating: " ", count: 65_536 - manifestText.utf8.count)
    _ = try readPackage(limit)
    refusal(limit + " ", "64 KiB")
    let deep = manifestText.replacingOccurrences(of: "[\"Game\"]", with: String(repeating: "[", count: 48_000))
    refusal(deep, line: 7)
    let files = manifestPaths + (0..<59).map { "Sources/Base/F\($0).swift" }
    _ = try readPackage(paths: files)
    refusal(manifestText, paths: files + ["Sources/Base/Extra.swift"], "64 source paths")

    let extra = (0...4).map { ".target(name: \"A\($0)\")," }
    let eight = manifestText.replacingOccurrences(of: ".testTarget(", with: extra.prefix(4).joined() + ".testTarget(")
    let names = (0..<4).map { "Sources/A\($0)/File.swift" }
    _ = try readPackage(eight, paths: manifestPaths + names)
    let nine = eight.replacingOccurrences(of: ".testTarget(", with: extra[4] + ".testTarget(")
    refusal(nine, paths: manifestPaths + names, line: 14, "8 targets")
}
