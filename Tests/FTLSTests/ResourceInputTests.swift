import Foundation
import FTLS
import Testing

private typealias Project = WasmPackageSession
private typealias Input = Project.ResourceInput
private let base = "Sources/Math/Labels/"
private let palette = "Sources/Theme/Data/"
private let files = [
    SourceFile(name: "Sources/Math/Inc.swift", source: "public func step(_ n: Int) -> Int { n + 1 }"),
    SourceFile(name: "Sources/Theme/Id.swift", source: "public func seed(_ i: Int) -> Int { i }"),
    SourceFile(name: "Sources/API/Next.swift", source: "import Math\npublic func next(_ n: Int) -> Int { step(n) }"),
    SourceFile(name: "Sources/Testbed/Run.swift", source:
        "import API\nimport Theme\npublic func run(_ i: Int) -> Int { next(seed(i)) }")
]
private let first = Input(target: "Math", path: base + "A", bytes: [0, 1, 255])
private let second = Input(target: "Theme", path: palette + "A", bytes: [])
private let third = Input(target: "Math", path: base + "Café.txt", bytes: [10])
private let inputs = [second, third, first]

private func select(_ resources: [Input] = inputs, root: String = "Labels") throws -> Project.Selection {
    let manifest = """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Moon", products: [
            .library(name: "Moon", targets: ["Testbed"])
        ], targets: [
            .target(name: "Math", resources: [.copy("\(root)")]),
            .target(name: "Theme", resources: [.copy("Data")]),
            .target(name: "API", dependencies: ["Math"]),
            .target(name: "Testbed", dependencies: ["API", "Theme"])
        ])
        """
    let local = try Project.Manifest(.init(name: "Package.swift", source: manifest),
                                     paths: files.map(\.name), resourcePaths: resources.map(\.path))
    return try local.selection(package: "moon-id", product: "Moon", kind: .library)
}

private func host(_ id: UInt8 = 1) throws -> Project.ToolchainDigests {
    try .init(compiler: .init(repeating: id, count: 32), runtime: .init(repeating: 2, count: 32))
}

private func compare(_ resources: [Input], _ previous: Project.DependencyCache?, hits: [String],
                     root: String = "Labels", id: UInt8 = 1, flags: Configuration = .init()) throws -> Project.Build {
    let pick = try select(resources, root: root)
    var warm = try pick.makeSession(sources: files, resources: resources, matching: pick,
                                    configuration: flags, toolchain: host(id), reusing: previous)
    var cold = try pick.makeSession(sources: files.reversed(), resources: resources.reversed(), configuration: flags)
    let result = try warm.compile()
    let check = try cold.compile()
    #expect(result.reusedDependencies == hits)
    #expect(result.resources == check.resources)
    #expect(result.bytes == check.bytes)
    #expect(result.resources.map(\.copy) == pick.resources)
    #expect(result.resources.allSatisfy { $0.package == "moon-id" })
    return result
}

@Test func copiedBytesAreCacheInputs() throws {
    let built = try compare(inputs, nil, hits: [])
    #expect(built.resources.map(\.bytes) == [first.bytes, third.bytes, second.bytes])
    let old = try #require(built.dependencies)
    _ = try compare(inputs.reversed(), old, hits: ["Math", "API", "Theme"])
    let changed = Input(target: first.target, path: first.path, bytes: [0, 1, 254])
    let updated = try compare([third, changed, second], old, hits: ["Theme"])
    #expect(updated.resources.first?.bytes == changed.bytes)
    #expect(built.resources.first?.bytes == first.bytes)
    let smaller = try compare([second, first], old, hits: ["Theme"])
    let renamed = Input(target: third.target, path: base + "Cafe\u{301}.txt", bytes: third.bytes)
    _ = try compare([second, first, renamed], old, hits: ["Theme"])
    let flat = try compare([second, first], smaller.dependencies, hits: ["Theme"], root: "Labels/A")
    #expect(smaller.resources[0].copy.path == flat.resources[0].copy.path)
    #expect(smaller.resources[0].copy.destination == "Labels/A")
    #expect(flat.resources[0].copy.destination == "A")
    let deeper = [Input(target: "Theme", path: palette + "One/A", bytes: []),
                  Input(target: "Theme", path: palette + "Two/A", bytes: [0, 255])]
    let names = try compare([first, third] + deeper, old, hits: ["Math", "API"])
    #expect(names.resources.suffix(2).map(\.copy.destination) == ["Data/One/A", "Data/Two/A"])
    #expect(names.resources.suffix(2).map(\.bytes) == [[], [0, 255]])
    _ = try compare(inputs, old, hits: [], id: 3)
    _ = try compare(inputs, old, hits: [], flags: .init(wasmFuel: 300))
    _ = try compare(inputs, updated.dependencies, hits: ["Theme"])
    _ = try compare(inputs, old, hits: ["Math", "API", "Theme"])
}

@Test func grantsAreExactAndAtomic() throws {
    let pick = try select()
    let alias = Input(target: third.target, path: base + "Cafe\u{301}.txt", bytes: third.bytes)
    let wrong = Input(target: second.target, path: first.path, bytes: first.bytes)
    let extra = Input(target: first.target, path: base + "New", bytes: [])
    let maximum = Input(target: first.target, path: first.path, bytes: .init(repeating: 0, count: 2 * 1024 * 1024))
    let over = Input(target: first.target, path: first.path, bytes: maximum.bytes + [0])
    let minimal = try select([maximum, second])
    let _ = try minimal.makeSession(sources: files, resources: [maximum, second])
    func reject(_ grant: [Input], _ expected: String) {
        do {
            _ = try pick.makeSession(sources: files, resources: grant)
            Issue.record("accepted invalid grant")
        } catch let error as CompilerDiagnostic { #expect(error.message.contains(expected)) }
        catch { Issue.record("unexpected error \(error)") }
    }
    reject([first, second], third.path)
    reject([first, second, alias], third.path)
    reject([wrong, second, third], first.path)
    reject([first, first, third], "duplicate")
    reject(inputs + [extra], "unexpected")
    reject([maximum, second, third], "total")
    reject([over, second, third], "file exceeds 2 MiB")
    reject(Array(repeating: first, count: 129), "128")
    do {
        _ = try pick.makeSession(sources: files, resources: inputs, matching: minimal)
        Issue.record("accepted changed selection")
    } catch let error as CompilerDiagnostic { #expect(error.message.contains("disagree")) }
    var session = try pick.makeSession(sources: files, resources: inputs)
    let original = try session.compile()
    let edit = try #require(files.last)
    try session.update(.init(name: edit.name, source: "public func broken("), in: "Testbed")
    #expect(throws: CompilerDiagnostic.self) { try session.compile() }
    #expect(session.lastSuccessfulBuild?.resources == original.resources)
    #expect(session.lastSuccessfulBuild?.bytes == original.bytes)
    try session.update(edit, in: "Testbed")
    let restored = try session.compile()
    #expect(restored.resources == original.resources)
    #expect(restored.bytes == original.bytes)
}
