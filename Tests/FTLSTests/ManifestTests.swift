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

@Test func requestedProductHasExactSpelling() throws {
    let manifest = try readPackage()
    _ = try manifest.selection(package: "board", product: "ScoreKit", kind: .library)
    #expect(throws: CompilerDiagnostic.self) {
        try manifest.selection(package: "board", product: "Score\u{212A}it", kind: .library)
    }
    #expect(throws: CompilerDiagnostic.self) {
        try readPackage(manifestText.replacingOccurrences(of: "ScoreKit", with: "Score\u{212A}it"))
    }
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
        ("products:", "platforms: [.iOS(.v19)], products:", 6),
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
            line: 6, "nonempty platforms")
}

@Test func checkEvenUnselectedDeclarations() {
    for (needle, replacement) in [
        ("\"Board\"", "\"\""), ("\"2048\"", "\"scoreKIT\""), ("[\"Game\"]", "[\"Score\"]"),
        (".library(", ".executable("), ("\"Score\", \"Base\"", "\"Base\", \"Base\""),
        ("\"Score\", \"Base\"", "\"Score\", \"Specs\""),
        (".target(name: \"Base\")", ".target(name: \"Base\", dependencies: [\"Score\"])"),
        ("\"Specs\"", "\"sCOre\""), ("\"Specs\"", "\"Not-A-Module\""),
        ("[\"Score\"]),\n    ]", "[\"Missing\"]),\n    ]"),
        ("[\"Score\"]),\n    ]", "[\"Specs\"]),\n    ]"),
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
    for extra in ["Sources/Score/main.swift", "Sources/Base/Folder.docc/Extra.swift",
                  "Sources/Score/Hidden/logic+bonus.swift", "Sources/Game/../View.swift",
                  "Sources/Score/Package.swift", "Sources/Score/.private.swift", "Sources/Base/Rules.m"] {
        refusal(manifestText, paths: manifestPaths + [extra])
    }
}

@Test func unusedConventionalPathsAreReported() throws {
    let extra = ["Tests/Base/File.swift", "Sources/Extra/File.swift"]
    let full = try readPackage(paths: manifestPaths + extra)
    #expect(full.unassignedPaths == extra.sorted())
    #expect(full.products.map(\.targets) == (try readPackage()).products.map(\.targets))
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

    let extra = (0..<29).map { ".target(name: \"A\($0)\")," }
    let names = (0..<29).map { "Sources/A\($0)/File.swift" }
    let full = manifestText.replacingOccurrences(of: ".testTarget(", with: extra.dropLast().joined() + ".testTarget(")
    _ = try readPackage(full, paths: manifestPaths + names.dropLast())
    let overflow = full.replacingOccurrences(of: ".testTarget(", with: extra.last! + ".testTarget(")
    refusal(overflow, paths: manifestPaths + names, line: 14, "32 targets")
}

@Test func testsCanDependOnExecutables() throws {
    func withTests(_ dependencies: String) -> String {
        manifestText.replacingOccurrences(of: "Specs\", dependencies: [\"Score\"]",
                                          with: "Specs\", dependencies: [\(dependencies)]")
    }
    let root = try readPackage()
    let game = try root.selection(package: "local", product: "2048", kind: .snapshotView)
    let score = try root.selection(package: "local", product: "ScoreKit", kind: .library)
    for edges in [#""Game""#, #""Score""#, #""Game", "Score""#, #""Score", "Game""#] {
        let manifest = try readPackage(withTests(edges))
        #expect(try manifest.selection(package: "local", product: "2048", kind: .snapshotView) == game)
        #expect(try manifest.selection(package: "local", product: "ScoreKit", kind: .library) == score)
        for kind in [WasmPackageSession.Product.Kind.library, .command, .snapshotView] {
            do {
                _ = try manifest.selection(package: "local", product: "Specs", kind: kind)
                Issue.record("test target selected")
            } catch let issue as CompilerDiagnostic {
                #expect(issue.message.contains("cannot run tests yet"))
            }
        }
    }
    let named = try readPackage(withTests(#""Game""#).replacingOccurrences(of: "2048", with: "Specs"))
    #expect(try named.selection(package: "local", product: "Specs", kind: .command).targets == game.targets)
    refusal(withTests(#""Game", "Game""#), line: 14, "duplicate dependency")
    refusal(withTests(#""Gone""#))
    refusal(withTests(#""Specs""#))
    refusal(withTests(#""Game""#).replacingOccurrences(of: #"["Score", "Base"]"#, with: #"["Specs"]"#))
    refusal(withTests(#""Game", "Score""#).replacingOccurrences(of: #"["Base"]"#, with: #"["Game"]"#))
}

@Test func testsDoNotContributeToExecutableImages() throws {
    let without = """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Board", products: [.executable(name: "Run", targets: ["Game"])],
            targets: [.executableTarget(name: "Game")])
        """
    let with = without.replacingOccurrences(of: "Game\")]", with:
        "Game\"), .testTarget(name: \"Checks\", dependencies: [\"Game\"])]")
    for (kind, path, source) in [
        (WasmPackageSession.Product.Kind.command, "Sources/Game/main.swift", "print(\"Ready\")"),
        (.snapshotView, "Sources/Game/App.swift", """
            import SwiftUI
            @main struct Board: App { var body: some Scene { WindowGroup { Card() } } }
            struct Card: View { var body: some View { Text("Ready") } }
            """),
    ] {
        let files = [SourceFile(name: path, source: source)]
        var images = [[UInt8]]()
        for (manifest, paths) in [(without,[path]), (with,[path,"Tests/Checks/Test.swift"])] {
            let input = try readPackage(manifest, paths: paths)
            let grant = try input.selection(package: "board", product: "Run", kind: kind)
            #expect(grant.targets.flatMap(\.paths) == [path])
            var session = try grant.makeSession(sources: files)
            images.append(try session.compile().bytes)
        }
        #expect(!images[0].isEmpty && images[0] == images[1])
    }
}

@Test func independentProductLimits() throws {
    let products = (0..<33).map { ".executable(name: \"Tool\($0)\", targets: [\"M\($0)\"])" }
    let targets = (0..<33).map { ".executableTarget(name: \"M\($0)\")" }
    let files = (0..<33).map { "Sources/M\($0)/main.swift" }
    func package(_ n: Int) -> String {
        """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Tools", products: [\(products.prefix(n).joined(separator: ","))],
                              targets: [\(targets.prefix(n).joined(separator: ","))])
        """
    }
    for count in [8, 9, 11, 32] {
        let parsed = try readPackage(package(count), paths: Array(files.prefix(count)))
        #expect(parsed.products.count == count)
        for i in 0..<count {
            let selection = try parsed.selection(package: "tools", product: "Tool\(i)", kind: .command)
            #expect(selection.targets.map(\.name) == ["M\(i)"])
            #expect(selection.targets.flatMap(\.paths) == [files[i]])
        }
    }
    refusal(package(33), paths: files, line: 3, "32 products")
}

@Test func selectedTargetLimitIncludesAllRoots() throws {
    let names = (0..<9).map { "M\($0)" }
    let paths = names.map { "Sources/\($0)/File.swift" }
    func package(_ roots: String, join: Bool = false) -> String {
        let targets = names.enumerated().map { i, name in
            let edge = i == 0 || (i == 8 && !join) ? "" : ", dependencies: [\"M\(i-1)\"]"
            return ".target(name: \"\(name)\"\(edge))"
        }
        return """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Tools", products: [.library(name: "Pair", targets: [\(roots)])],
                              targets: [\(targets.joined(separator: ","))])
        """
    }
    // M6 is already reachable from M7. M8 adds a distinct ninth target.
    let pair = try readPackage(package(#""M7","M6""#), paths: paths)
    #expect(pair.products.first?.targets.map(\.name) == Array(names.prefix(8)))
    let union = try readPackage(package(#""M7","M8""#), paths: paths)
    #expect(union.products.isEmpty)
    #expect(union.withheldTargets.isEmpty)
    #expect(union.withheldProducts.map(\.name) == ["Pair"])
    do {
        _ = try union.selection(package: "tools", product: "Pair", kind: .library)
        Issue.record("granted nine modules across two roots")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.line == 3)
        #expect(issue.message.contains("more than 8 targets in product 'Pair'"))
    }
    let small = try readPackage(package(#""M0""#, join: true), paths: paths)
    #expect(small.withheldTargets.map(\.name) == ["M8"])
    #expect(small.withheldTargets.first?.diagnostic.line == 4)
    #expect(small.withheldProducts.isEmpty)
    let selected = try small.selection(package: "tools", product: "Pair", kind: .library)
    #expect(selected.targets.flatMap(\.paths) == [paths[0]])
}

@Test func withheldClosuresStillCheckAllEdges() throws {
    let names = (0..<32).map { "M\($0)" }
    let paths = names.map { "Sources/\($0)/Value.swift" }
    func package(_ last: String = "", extra: String = "") -> String {
        let targets = names.enumerated().map { i, name in
            let edge = i == 0 ? last : ", dependencies: [\"M\(i-1)\"]"
            return ".target(name: \"\(name)\"\(edge))"
        }
        return """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Shelf", products: [
            .library(name: "Large", targets: ["M31"\(extra)]),
            .library(name: "Small", targets: ["M7"]),
            .library(name: "AlsoLarge", targets: ["M0", "M8"])
        ], targets: [\(targets.reversed().joined(separator: ","))])
        """
    }
    let manifest = try readPackage(package(), paths: paths)
    #expect(manifest.products.map(\.name) == ["Small"])
    #expect(manifest.withheldProducts.map(\.name) == ["Large", "AlsoLarge"])
    #expect(manifest.withheldTargets.map(\.name) == Array(names.dropFirst(8).reversed()))
    for (product, root) in [("Large", "M31"), ("AlsoLarge", "M8")] {
        do {
            _ = try manifest.selection(package: "tools", product: product, kind: .library)
            Issue.record("granted \(product)")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == "Example/Package.swift")
            #expect(issue.message.contains("'\(product)' needs '\(root)'"))
        }
    }
    let granted = try manifest.selection(package: "tools", product: "Small", kind: .library)
    #expect(granted.targets.flatMap(\.paths) == Array(paths.prefix(8)))
    refusal(package(#", dependencies: ["Gone"]"#), paths: paths, "Gone")
    refusal(package(#", dependencies: ["M31"]"#), paths: paths, "cyclic")
    refusal(package(extra: #", "Missing""#), paths: paths, "Missing")
    refusal(package().replacingOccurrences(of: "AlsoLarge", with: "Large"), paths: paths, "duplicate product")
}

private func platforms(_ minimums: String) -> String {
    manifestText.replacingOccurrences(of: "products:", with: "platforms: [\(minimums)], products:")
}

@Test func literalPlatformMinimums() throws {
    let original = try readPackage()
    #expect(original.platforms.isEmpty)
    let reader = try readPackage(platforms(".macOS(.v14), .iOS(.v17),"))
    #expect(reader.platforms.map(\.name) == [.macOS, .iOS])
    #expect(reader.platforms.map(\.version) == ["14.0", "17.0"])
    let reversed = try readPackage(platforms(".iOS(.v17), .macOS(.v14)"))
    #expect(reversed.platforms.map(\.major) == [17, 14])
    for (name, majors) in [("macOS", Array(11...15) + [26]), ("iOS", Array(8...18) + [26])] {
        for major in majors {
            let value = try readPackage(platforms(".\(name)(.v\(major))"))
            #expect(value.platforms.map(\.major) == [major])
            let a = try value.selection(package: "local", product: "ScoreKit", kind: .library)
            let b = try original.selection(package: "local", product: "ScoreKit", kind: .library)
            #expect(a == b)
        }
    }
}

@Test func unsupportedPlatformForms() {
    for invalid in [
        ".iOS(.v19)", ".macOS(.v16)", ".macOS(.v27)", ".iOS(.v27)",
        ".iOS(.v7)", ".iOS(.v017)", ".macOS(.v10_15)", ".watchOS(.v10)", ".macCatalyst(.v16)",
        ".custom(\"Example\", versionString: \"17.0\")", ".iOS(\"17.0\")", ".macOS(version)",
        ".macOS(.v13)", "#if os(iOS)\n.iOS(.v17)\n#endif",
    ] {
        refusal(platforms(".macOS(.v14),\n" + invalid), line: 7)
    }
    refusal(platforms(".iOS(.v17),\n.iOS(.v18)"), line: 7, "duplicate platform")
    refusal(platforms(".iOS(.v16)").replacingOccurrences(of: "products:", with: "platforms: [], products:"), line: 6)
}

@Test func metadataDoesNotGrantAvailability() throws {
    let files = [
        SourceFile(name: manifestPaths[2], source: "import Base\npublic func score(_ x: Int32) -> Int32 { twice(x) }"),
        SourceFile(name: manifestPaths[3], source: "public func twice(_ x: Int32) -> Int32 { x * 2 }"),
    ]
    func build(_ text: String, _ input: [SourceFile]) throws -> [UInt8] {
        let choice = try readPackage(text).selection(package: "local", product: "ScoreKit", kind: .library)
        var session = try choice.makeSession(sources: input)
        return try session.compile().bytes
    }
    let plain = try build(manifestText, files)
    for text in [platforms(".iOS(.v8)"), platforms(".macOS(.v26), .iOS(.v26)")] {
        #expect(try build(text, files) == plain)
        for source in [
            "@available(iOS 17, *)\npublic func twice(_ x: Int32) -> Int32 { x * 2 }",
            "public func twice(_ x: Int32) -> Int32 { if #available(iOS 17, *) { return x * 2 }; return 0 }",
        ] {
            let edit = SourceFile(name: files[1].name, source: source)
            #expect(throws: CompilerDiagnostic.self) { _ = try build(text, [files[0], edit]) }
        }
    }
}
