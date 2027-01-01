import Foundation
import FTLS
import Testing

private typealias Project = WasmPackageSession
private let chapter = """
    import Foundation
    public enum Chapter {
        public static var heading: String {
            guard let file = Bundle.module.url(forResource: "Cover", withExtension: "txt", subdirectory: "Book"),
                  let title = try? String(contentsOf: file, encoding: .utf8) else { return "Unknown" }
            return title
        }
    }
    """
private let main = "import Reading\nprint(Chapter.heading)"
private let entry = "Sources/App/main.swift"
private let page = "Sources/Reading/Page.swift"

private func command(_ data: [UInt8], _ body: String = main, provider: String = chapter,
                     name: String = "Cover.txt", cache: Project.DependencyCache? = nil,
                     extra: String? = nil, flags: Configuration = .init()) throws -> Project {
    let package = """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Sample", products: [.executable(name: "App", targets: ["App"])], targets: [
            .target(name: "Reading", resources: [.copy("Files/Book")]),
            .executableTarget(name: "App", dependencies: ["Reading"])
        ])
        """
    var files = [SourceFile(name: page, source: provider), SourceFile(name: entry, source: body)]
    if let extra { files.append(SourceFile(name: "Sources/App/Local.swift", source: extra)) }
    let input = Project.ResourceInput(target: "Reading", path: "Sources/Reading/Files/Book/" + name, bytes: data)
    let manifest = try Project.Manifest(.init(name: "Package.swift", source: package),
                                        paths: files.map(\.name), resourcePaths: [input.path])
    let selected = try manifest.selection(package: "folder", product: "App", kind: .command)
    let toolchain = try Project.ToolchainDigests(compiler: .init(repeating: 1, count: 32),
                                                 runtime: .init(repeating: 2, count: 32))
    return try selected.makeSession(sources: files, resources: [input], configuration: flags,
                                    toolchain: toolchain, reusing: cache)
}

@Test func linkedResourceText() throws {
    for flags in [Configuration(typeChecking: .explicit), Configuration(typeChecking: .fast)] {
        for bytes: [UInt8] in [[], [0, 65, 0], [13, 10, 13], Array("📝 é e\u{301}".utf8), [255]] {
            var session = try command(bytes, flags: flags)
            let build = try session.compile()
            #expect(build.modules.map(\.name) == ["Reading", "App"])
            #expect(build.resources.map(\.bytes) == [bytes])
            let expected = bytes == [255] ? Array("Unknown".utf8) : bytes
            #expect(Data(build.bytes).range(of: Data(expected + [10])) != nil)
            var warm = try command(bytes, cache: build.dependencies, flags: flags)
            let hit = try warm.compile()
            #expect(hit.reusedDependencies == ["Reading"])
            #expect(hit.bytes == build.bytes)
        }
    }
}

@Test func resourceTextEdits() throws {
    let bytes = Array("café".utf8)
    var original = try command(bytes)
    let before = try original.compile()
    let edited = Array("cafe\u{301}".utf8)
    var changed = try command(edited, cache: before.dependencies)
    var cold = try command(edited)
    let second = try changed.compile()
    #expect(second.reusedDependencies.isEmpty)
    #expect(second.bytes != before.bytes)
    #expect(try cold.compile().bytes == second.bytes)
    var missing = try command(bytes, name: "Other.txt", cache: before.dependencies)
    let fallback = try missing.compile()
    #expect(fallback.reusedDependencies.isEmpty)
    #expect(Data(fallback.bytes).range(of: Data("Unknown\n".utf8)) != nil)
    try original.update(.init(name: page, source: chapter + "}"), in: "Reading")
    #expect(throws: CompilerDiagnostic.self) { _ = try original.compile() }
    #expect(original.lastSuccessfulBuild?.resources == before.resources)
    #expect(original.lastSuccessfulBuild?.bytes == before.bytes)
    try original.update(.init(name: page, source: chapter.replacingOccurrences(of: "Cover", with: "Back")), in: "Reading")
    #expect(try original.compile().bytes == fallback.bytes)
    try original.update(.init(name: page, source: chapter), in: "Reading")
    #expect(try original.compile().bytes == before.bytes)
}

@Test func resourceTextScope() throws {
    for body in ["print(Chapter.heading)", "import Reading\nprint(Chapter.missing)",
                 "import Reading\nprint(Other.heading)",
                 "import Reading\nif let Chapter = readLine() { print(Chapter.heading) }"] {
        var session = try command([65], body)
        #expect(throws: CompilerDiagnostic.self) { _ = try session.compile() }
    }
}

@Test func commandUsesOnlyItsOwnTextImports() throws {
    let local = "enum Chapter { static var heading: Int { 7 } }"
    let body = "print(Chapter.heading)"
    // A dependency can own the same namespace. Importing it in another
    // file cannot turn this file's integer into a String operand.
    var inline = try command([65], local + "\n" + body)
    let original = try inline.compile()
    var sibling = try command([65], body, extra: "import Reading\n" + local)
    let first = try sibling.compile()
    #expect(first.bytes == original.bytes)
    var stored = try command([65], "enum Chapter { static let heading: Int = 7 }\n" + body)
    let constant = try stored.compile()
    #expect(constant.bytes == first.bytes)

    // An explicit import with a shadowing local type must not print A.
    try sibling.update(.init(name: entry, source: main), in: "App")
    do {
        _ = try sibling.compile()
        Issue.record("a local Int was silently replaced by imported text")
    } catch let error as CompilerDiagnostic {
        #expect(error.file == entry)
        #expect(error.line == 2)
        #expect(error.message.contains("Chapter"))
        #expect(error.message.contains("Reading"))
    }
    #expect(sibling.lastSuccessfulBuild?.bytes == first.bytes)
    try sibling.update(.init(name: entry, source: body), in: "App")
    #expect(try sibling.compile().bytes == first.bytes)
}

@Test func resourceImportsAfterTriviaAndSwift() throws {
    var original = try command([65])
    let baseline = try original.compile()
    for prefix in ["// note\n", "/* leading */\nimport Swift\n", "import Swift; "] {
        var session = try command([65], provider: prefix + chapter)
        #expect(try session.compile().bytes == baseline.bytes)
    }
    var unknown = try command([65], provider: "import Missing\n" + chapter)
    do {
        _ = try unknown.compile()
        Issue.record("an unsupported import was ignored")
    } catch let error as CompilerDiagnostic {
        #expect(error.file == page)
        #expect(error.line == 1)
        #expect(error.message.contains("Missing"))
    }
}

@Test func resourceTextBudget() throws {
    var edge = try command(.init(repeating: 65, count: 65_503))
    _ = try edge.compile()
    for (bytes, body): ([UInt8], String) in [
        (.init(repeating: 65, count: 65_504), main),
        (.init(repeating: 65, count: 32_752), main + "\nprint(Chapter.heading)"),
        ([0xef, 0xbb, 0xbf, 65], main)
    ] {
        var session = try command(bytes, body)
        #expect(throws: CompilerDiagnostic.self) { _ = try session.compile() }
    }
}
@Test func resourceCandidateRollback() throws {
    var installed = try command([65])
    var active = try installed.compile()
    let first = active
    func rebuild(_ bytes: [UInt8], _ source: String) throws {
        var candidate = try command(bytes, source, cache: active.dependencies)
        active = try candidate.compile()
    }

    #expect(throws: CompilerDiagnostic.self) { try rebuild([66], main + "}") }
    #expect(active.bytes == first.bytes)
    #expect(active.resources.map(\.bytes) == [[65]])
    #expect(throws: CompilerDiagnostic.self) { try rebuild([0xef, 0xbb, 0xbf], main) }
    #expect(active.bytes == first.bytes)
    #expect(active.resources.map(\.bytes) == [[65]])

    try rebuild([66], main)
    #expect(active.reusedDependencies.isEmpty)
    #expect(active.bytes != first.bytes)
    #expect(active.resources.map(\.bytes) == [[66]])
    var fresh = try command([66])
    #expect(try fresh.compile().bytes == active.bytes)
}

@Test func resourceNamespaceShadowing() throws {
    for declaration in ["struct Chapter { let age: Int }", "enum Chapter { case first }",
                        "typealias Chapter = Int"] {
        var session = try command([65], extra: declaration)
        do {
            _ = try session.compile()
            Issue.record("used an imported text property hidden by \(declaration)")
        } catch is CompilerDiagnostic {}
    }
}
