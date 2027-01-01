import Foundation
import FTLS
import Testing

private typealias Manifest = WasmPackageSession.Manifest
private let paths = ["Code/Sub/B.swift", "Code/A.swift", "Tests/T.swift", "Other/C.swift"]
private let suite = #", .testTarget(name: "Suite", dependencies: ["Core"], path: "Tests")"#

private func parse(_ spec: String, _ inventory: [String] = paths) throws -> Manifest {
    let code = """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(
            name: "FieldStudy",
            products: [.library(name: "Game", targets: ["Core"])],
            targets: [.target(name: "Core", \(spec)]
        )
        """
    return try Manifest(.init(name: "Package.swift", source: code), paths: inventory)
}

private func rejects(_ spec: String, _ mention: String, _ inventory: [String] = paths) {
    do {
        _ = try parse(spec, inventory)
        Issue.record("unexpected acceptance of \(spec) with \(inventory)")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.line == 6)
        #expect(issue.message.contains("Core"))
        #expect(issue.message.contains(mention))
    } catch { Issue.record("unexpected error \(error)") }
}

@Test func resolveLocalTargetPaths() throws {
    for (arguments, files, unused) in [
        (#"path: ".")"#, paths.sorted(), []),
        (#"path: ".", exclude: ["Tests"])"# + suite, ["Code/A.swift","Code/Sub/B.swift","Other/C.swift"], []),
        (#"path: ".", sources: ["Code"])"# + suite, ["Code/A.swift","Code/Sub/B.swift"], ["Other/C.swift"]),
        (#"path: "Code", sources: ["Sub/B.swift"])"#, ["Code/Sub/B.swift"], ["Code/A.swift","Other/C.swift","Tests/T.swift"]),
        (#"path: ".", exclude: ["Code/Sub"], sources: ["Code"])"#, ["Code/A.swift"], ["Code/Sub/B.swift","Other/C.swift","Tests/T.swift"]),
        (#"path: "Code", exclude: ["A.swift"], sources: ["."])"#, ["Code/Sub/B.swift"], ["Code/A.swift","Other/C.swift","Tests/T.swift"]),
        (#"path: ".", exclude: ["Code/A.swift"], sources: ["Code/A.swift","Other/C.swift"])"#, ["Other/C.swift"], ["Code/A.swift","Code/Sub/B.swift","Tests/T.swift"]),
    ] {
        let found = try parse(arguments)
        let selected = try found.selection(package: "local", product: "Game", kind: .library)
        #expect(selected.targets.map(\.paths) == [files])
        #expect(found.unassignedPaths == unused)
        let base = files.enumerated().map { index, path in
            SourceFile(name: path, source: "public func value\(index)() -> Int { \(index + 1) }")
        }
        var build = try selected.makeSession(sources: base)
        let bytes = try build.compile().bytes
        #expect(bytes.starts(with: [0,97,115,109]))
        for path in unused {
            #expect(throws: CompilerDiagnostic.self) {
                _ = try selected.makeSession(sources: base + [.init(name: path, source: "")])
            }
        }
    }
}

@Test func nestedTargetOwnership() throws {
    let child = #", .target(name: "Leaf", path: "Code/Sub")"#
    for spec in [#"path: "Code", exclude: ["Sub"])"# + child,
                 #"path: "Code", sources: ["A.swift"])"# + child,
                 #"path: "Code", sources: ["A.swift"]), .target(name: "Leaf", path: "Code", sources: ["Sub"])"#] {
        let result = try parse(spec)
        #expect(result.products[0].targets[0].paths == ["Code/A.swift"])
        #expect(result.unassignedPaths == ["Other/C.swift", "Tests/T.swift"])
    }
    rejects(#"path: "Code")"# + child, "Code/Sub/B.swift")
    rejects(#"path: ".")"# + suite, "Tests/T.swift")
    rejects(#"path: ".", sources: ["Code","Code/A.swift"])"#, "Code/A.swift")
    rejects(#"path: "Code", exclude: ["Gone"])"#, "Code/Gone")
    rejects(#"path: "Code", sources: ["Missing.swift"])"#, "Code/Missing.swift")
    rejects(#"path: ".", sources: ["Package.swift"])"#, "Package.swift")
    rejects(#"path: ".", sources: [])"#, ".")
    rejects(#"path: "Code", exclude: ["."])"#, "Code")
    rejects(#"path: "Code", sources: ["A.swift"], exclude: ["Sub"])"#, "exclude")
}

@Test func pathBoundariesAndAliases() throws {
    for path in ["", "/Code", "Code/", "Code//Sub", "./Code", "Code/..", "Code/../Other",
                 "../Code", "Code%2FSub", ".cache", "Code.bundle", "code", "Code/A.swift", "Code\\Sub"] {
        rejects("path: \"\(path)\")", path.isEmpty ? "''" : path)
    }
    for extra in ["Code/main.swift", "code/Read.swift", "Code/Sub/a.swift", "code/A.swift",
                  "Code/./C.swift", "Code/C.Swift", "Code/.index.swift", "Code/Package.swift"] {
        rejects(#"path: ".")"#, extra, paths + [extra])
    }
    let inventory = ["Code/A.swift","CodeExtra/C.swift"]
    let local = try parse(#"path: "Code")"#, inventory)
    #expect(local.unassignedPaths == ["CodeExtra/C.swift"])
    rejects(#"path: ".", exclude: ["Code/A.swift"])"#, "Code/A.swift", paths + ["Code/A.swift"])
    rejects(#"path: "Code", sources: ["../Other/C.swift"])"#, "../Other/C.swift")
    let many = (0..<65).map { "\"F\($0).swift\"" }.joined(separator: ",")
    rejects("path: \"Code\", sources: [\(many)])", "Code")
}
