import Foundation
@testable import FTLS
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
private let path = "Sources/Reading/Page.swift"

private func project(_ text: String = chapter, _ bytes: [UInt8] = [65], _ name: String = "Cover.txt",
                     extra: String? = nil) throws -> Project {
    let package = """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Sample", products: [.library(name: "App", targets: ["App"])], targets: [
            .target(name: "Reading", resources: [.copy("Files/Book")]),
            .target(name: "Other", resources: [.copy("Files/Book")]),
            .target(name: "App", dependencies: ["Reading", "Other"])
        ])
        """
    var sources = [
        SourceFile(name: path, source: text),
        SourceFile(name: "Sources/Other/Title.swift", source: chapter),
        SourceFile(name: "Sources/App/Edit.swift", source: "public func edit(_ i: Int) -> Int { i }")
    ]
    if let extra { sources.append(SourceFile(name: "Sources/Reading/Extra.swift", source: extra)) }
    let resources = [
        Project.ResourceInput(target: "Reading", path: "Sources/Reading/Files/Book/" + name, bytes: bytes),
        Project.ResourceInput(target: "Other", path: "Sources/Other/Files/Book/Cover.txt", bytes: [66])
    ]
    let manifest = try Project.Manifest(.init(name: "Package.swift", source: package),
                                        paths: sources.map(\.name), resourcePaths: resources.map(\.path))
    let selected = try manifest.selection(package: "folder", product: "App", kind: .library)
    return try selected.makeSession(sources: sources, resources: resources)
}

private func read(_ text: String = chapter, _ bytes: [UInt8] = [65], _ name: String = "Cover.txt",
                  extra: String? = nil, available: Int = 65_504) throws -> BundleTextModule {
    let input = try project(text, bytes, name, extra: extra)
    return try input.bundleText(in: "Reading", available: available)
}

@Test func immutableUTF8AndTargetIdentity() throws {
    for bytes: [UInt8] in [[], [0, 97, 0], [13, 10, 13], Array("📝 é e\u{301}".utf8)] {
        let value = try read(chapter, bytes)
        #expect(value.package == "folder")
        #expect(value.target == "Reading")
        #expect(value.byteCount == bytes.count)
        #expect(value.members.map(\.owner) == ["Chapter"])
        #expect(value.members.map(\.name) == ["heading"])
        #expect(value.members.map(\.bytes) == [bytes])
    }
    let fallback = Array("Unknown".utf8)
    for bytes: [UInt8] in [[0xff, 0xfe, 65], [0xc0, 0x80], [0xf0, 0x9f, 0x92], [0xed, 0xa0, 0x80]] {
        #expect(try read(chapter, bytes).members.first?.bytes == fallback)
    }
    let nested = try read(chapter, [67], "Inside/Cover.txt")
    #expect(nested.members.first?.bytes == fallback)
    var input = try project()
    let other = try input.bundleText(in: "Other")
    #expect(other.members.first?.bytes == [66])
    try input.update(.init(name: path, source: chapter.replacingOccurrences(of: "Cover", with: "New")), in: "Reading")
    let changed = try input.bundleText(in: "Reading")
    #expect(changed.members.first?.bytes == fallback)
    // A checked constant is not a guest-callable String export.
    do {
        _ = try input.compile()
        Issue.record("expected the scalar package compiler to refuse the String property")
    } catch is CompilerDiagnostic {}
}

@Test func resourceGuardScopeAndErrors() throws {
    let chain = """
        import Foundation
        public enum Index {
            public static var line: String {
                guard let a = Bundle.module.url(forResource: "Cover", withExtension: "txt", subdirectory: "Book")
                    else { return "missing" }
                guard let text = try? String(contentsOf: a, encoding: .utf8) else { return "bad\\ntext" }
                return text
            }
        }
        """
    #expect(try read(chain).members.first?.bytes == [65])
    #expect(try read(chain, [0xff]).members.first?.bytes == Array("bad\ntext".utf8))
    #expect(try read(chain, [66], "Absent.txt").members.first?.bytes == Array("missing".utf8))
    let pair = try read(chapter, [67], extra: chain)
    #expect(pair.byteCount == 2)
    #expect(Set(pair.members.map(\.owner)) == ["Index", "Chapter"])
    #expect(throws: CompilerDiagnostic.self) { try read(chapter, extra: chapter) }
    for (before, after) in [
        ("import Foundation", ""), ("public enum", "enum"), ("enum Chapter", "enum Bundle"),
        ("enum Chapter", "enum Chapter: Sendable"), ("public static", "static"),
        ("static var", "var"), ("heading:", "URL:"), ("heading:", "String:"),
        ("let file", "let String"), ("let title", "let file"), ("Bundle.module", "Bundle.main"),
        ("forResource:", "name:"), ("withExtension:", "ext:"), ("subdirectory:", "in:"),
        ("\"Cover\"", "title"), ("try?", "try"), ("try?", "try!"), ("String(", "Data("),
        ("contentsOf:", "file:"), ("contentsOf: file", "contentsOf: title"),
        ("encoding: .utf8", "encoding: .utf16"), ("encoding: .utf8", "encoding: Other.utf8"),
        ("return title", "return file"), ("return title", "return unresolved"),
        ("return \"Unknown\"", "return 1"), ("return \"Unknown\"", "return title"),
        ("return title", "print(title); return title")
    ] {
        let invalid = chapter.replacingOccurrences(of: before, with: after)
        for name in ["Cover.txt", "Other.txt"] {
            #expect(throws: CompilerDiagnostic.self) { try read(invalid, [65], name) }
        }
    }
}

@Test func bundlePathsAndBoundedText() throws {
    for file in ["cover.txt", "Cover.TXT", "Cover.txt/Inside.txt"] {
        do {
            _ = try read(chapter, [65], file)
            Issue.record("expected conflicting \(file)")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains(file))
        }
    }
    let composed = chapter.replacingOccurrences(of: "Cover", with: "Café")
    #expect(try read(composed, [66], "Café.txt").members.first?.bytes == [66])
    #expect(throws: CompilerDiagnostic.self) { try read(composed, [67], "Cafe\u{301}.txt") }
    for value in ["", ".", "..", "fr.lproj", "Book/../Book", "book", "/Book"] {
        let source = chapter.replacingOccurrences(of: "\"Book\"", with: "\"\(value)\"")
        #expect(throws: CompilerDiagnostic.self) { try read(source) }
    }
    for data: [UInt8] in [[0xef, 0xbb, 0xbf], [0xef, 0xbb, 0xbf, 65]] {
        #expect(throws: CompilerDiagnostic.self) { try read(chapter, data) }
    }
    let maximum = [UInt8](repeating: 120, count: 65_504)
    #expect(try read(chapter, maximum).byteCount == maximum.count)
    #expect(throws: CompilerDiagnostic.self) { try read(chapter, maximum + [120]) }
    let second = chapter.replacingOccurrences(of: "Chapter", with: "Part")
    #expect(throws: CompilerDiagnostic.self) { try read(chapter, [65, 66], extra: second, available: 3) }
    #expect(throws: CompilerDiagnostic.self) { try read(chapter, [], "Other.txt", available: 6) }
}

@Test func unsupportedBundleGetterPointsAtExpression() throws {
    for (before, after, line, detail) in [
        (#"return "Unknown""#, #"return "Unknown".lowercased()"#, 6, "expected a String literal fallback"),
        ("return title", "return title.uppercased()", 7, "expected a bound String")
    ] {
        let source = chapter.replacingOccurrences(of: before, with: after)
        do {
            _ = try read(source)
            Issue.record("accepted an unsupported String call")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == path)
            #expect(error.line == line)
            #expect(error.column > 1)
            #expect(error.message.contains("bundle getter 'Chapter.heading' is not supported yet"))
            #expect(error.message.contains(detail))
        }
    }
}

@Test func resourceChecksEveryBranch() throws {
    let missingFirst = """
        import Foundation
        public enum Part {
            public static var title: String {
                guard let first = Bundle.module.url(forResource: "Missing", withExtension: "txt")
                else { return "first" }
                guard let second = Bundle.module.url(forResource: "Cover", withExtension: "txt", subdirectory: "Book"),
                      let title = try? String(contentsOf: second, encoding: .utf8) else { return "second" }
                return title
            }
        }
        """
    #expect(try read(missingFirst).members.first?.bytes == Array("first".utf8))
    for (before, after) in [("Cover", "cover"), ("second, encoding:", "typo, encoding:"), ("\"second\"", "first")] {
        let invalid = missingFirst.replacingOccurrences(of: before, with: after)
        do {
            _ = try read(invalid)
            Issue.record("a failed first guard must not hide the invalid second guard")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == path)
            #expect(error.line >= 6)
        }
    }
    #expect(throws: CompilerDiagnostic.self) { try read(missingFirst, [0xef, 0xbb, 0xbf]) }
    let declaration = chapter.replacingOccurrences(of: "public enum Chapter", with: "public enum Bundle")
    #expect(throws: CompilerDiagnostic.self) { try read(chapter, extra: declaration) }
    let alias = chapter + "\ntypealias String = Int"
    #expect(throws: CompilerDiagnostic.self) { try read(alias) }
    let extensionSource = chapter + "\nextension Chapter {}"
    #expect(throws: CompilerDiagnostic.self) { try read(extensionSource) }
}

private let address = #"Bundle.module.url(forResource: "Cover", withExtension: "txt", subdirectory: "Book")"#
private let loadText = "try? String(contentsOf: file, encoding: .utf8)"
private let spellings = [
    """
    let candidate: URL? = \(address)
    guard let file = candidate, let title = \(loadText) else { return "Unknown" }
    return title
    """,
    """
    let file = \(address)
    if let file, let title = \(loadText) { return title }
    return "Unknown"
    """,
    """
    func locate() -> URL? { return \(address) }
    if let file = locate(), let title = \(loadText) { return title } else { return "Unknown" }
    """,
    """
    guard let file = \(address) else { return "Unknown" }
    let title: String? = \(loadText)
    guard let title else { return "Unknown" }
    return title
    """
]

private func namespace(_ statements: String) -> String {
    """
    import Foundation
    public enum Chapter {
        public static var heading: String {
            \(statements)
        }
    }
    """
}

@Test func equivalentBundleBindings() throws {
    let fallback = Array("Unknown".utf8)
    for body in spellings {
        let file = namespace(body)
        #expect(try read(file, [65]).members.first?.bytes == [65])
        #expect(try read(file, [255]).members.first?.bytes == fallback)
        #expect(try read(file, [65], "Other.txt").members.first?.bytes == fallback)
    }
    for (i, match, substitute) in [
        (0, "candidate: URL?", "candidate: String?"),
        (0, "let candidate", "var candidate"),
        (1, "Bundle.module", "Bundle.main"),
        (1, "encoding:", "options:"),
        (2, "-> URL?", "-> URL"),
        (2, "locate(),", "locate(1),"),
        (3, "title: String?", "title: URL?"),
        (3, ".utf8", ".ascii")
    ] {
        let source = namespace(spellings[i].replacingOccurrences(of: match, with: substitute))
        #expect(throws: CompilerDiagnostic.self) { try read(source) }
    }
    let shadow = "import Foundation\npublic enum Bundle { public static var module: String { return \"fake\" } }"
    #expect(throws: CompilerDiagnostic.self) { try read(chapter, extra: shadow) }
    let bare = chapter.replacingOccurrences(of: "import Foundation", with: "")
    #expect(throws: CompilerDiagnostic.self) { try read(bare) }
}
