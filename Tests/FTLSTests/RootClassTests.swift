import Foundation
import FTLS
import Testing

private let point = """
    public final class Point {
        public let value: Int
        public init(_ value: Int) { self.value = value }
    }
    """
private let box = """
    public final class Box {
        public let item: Point
        public init(_ input: Point) { self.item = input }
    }
    """

@Test func classOwnershipAndEdits() throws {
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    let target = Target.arm64(.linux)
    let input = SourceFile(name: "Point.swift", source: point)
    let owner = SourceFile(name: "Box.swift", source: box)
    session.update(owner)
    session.update(input)
    let check = try session.typeCheck(for: target)
    let original = try session.compile(to: target).bytes
    let api = session.moduleInterface
    let module = try #require(api)
    #expect(module.version == 112)
    #expect(try module.swiftDeclarations().contains("final public class"))
    let symbols = try session.definitions()
    let names = try session.declarationNames()
    #expect(check.symbols == symbols)
    #expect(check.declarationNames == names)
    #expect(names == [["Box.item", "Box.init", "Box.deinit"], ["Point.value", "Point.init", "Point.deinit"]])
    var objects: [String: String] = [:]
    try session.emitObjects { file, bytes in objects[file] = String(decoding: bytes, as: UTF8.self) }
    for (i, file) in [owner.name, input.name].enumerated() {
        let object = try #require(objects[file])
        for symbol in symbols[i] { #expect(object.contains(symbol)) }
        for symbol in symbols[1 - i] { #expect(!object.contains(symbol)) }
        #expect(object.contains("swift_allocObject"))
        #expect(object.contains("swift_deallocClassInstance"))
        #expect(object.contains("swift_release") == (i == 0))
        #expect(object.contains("swift_retain") == (i == 0))
    }
    let data = try JSONEncoder().encode(module)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(decoded == module)
    let json = String(decoding: data, as: UTF8.self)
    for invalid in [json.replacingOccurrences(of: "112", with: "111"),
                    json.replacingOccurrences(of: "Int", with: "Missing"),
                    json.replacingOccurrences(of: "value", with: "self"),
                    json.replacingOccurrences(of: "Box", with: "Point")] {
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let renamed = SourceFile(name: owner.name, source: box.replacingOccurrences(of: "item", with: "child"))
    session.update(renamed)
    let edited = try session.compile(to: target).bytes
    #expect(edited != original)
    #expect(try edited == compiler.compile(sources: [renamed, input], to: target).bytes)
    session.update(SourceFile(name: input.name, source: point.replacingOccurrences(of: "Point", with: "Other")))
    do {
        _ = try session.compile(to: target)
        Issue.record("accepted a reference to a removed class")
    } catch let error as CompilerDiagnostic {
        #expect(error.file == owner.name && error.line == 2 && error.message.contains("Point"))
    }
    #expect(session.moduleInterface == nil)
    session.update(owner)
    session.update(input)
    let restored = try session.compile(to: target).bytes
    #expect(restored == original)
}

@Test func classRefusals() throws {
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    for target in [Target.wasm, .arm64(.macOS)] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(point, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(point, to: .arm64(.linux)) }
    for (from, to, line, detail) in [
        ("let", "var", 2, "var"), ("Int", "String", 2, "String"),
        ("class Point", "class UInt32", 1, "UInt32"),
        ("value: Int", "value: Int?", 2, "value"),
        ("public let", "weak var", 2, "weak"),
        ("public init", "deinit", 3, "deinit"),
        ("Int) {", "Int) throws {", 3, "throws"),
        ("_ value:", "value:", 3, "unlabeled"),
        ("final class", "class", 1, "final"), ("class Point", "class Point: Base", 1, "header"),
        ("public final", "@MainActor public final", 1, "@MainActor"),
        ("_ value: Int", "_ value: Bool", 3, "initializer"),
        ("self.value = value", "self.value = value; work()", 3, "work"),
        ("self.value = value", "self.value = 42", 3, "value"),
        ("value: Int", "self: Int", 2, "self"),
        ("value }\n}", "value }\n    deinit {}\n}", 4, "deinit"),
        ("value }\n}", "value }\n    func test() {}\n}", 4, "func")
    ] {
        let bad = point.replacingOccurrences(of: from, with: to)
        do {
            _ = try compiler.compile(bad, to: .arm64(.linux))
            Issue.record("accepted \(bad)")
        } catch let error as CompilerDiagnostic {
            #expect(error.line == line && error.message.contains(detail), "\(error)")
        }
    }
    for extra in [point, "struct Point {}", "typealias Int = Bool", "public protocol Point {}",
                  "func build() -> Point { Point(2) }", "extension Point { func read() -> Int { value } }"] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(point + "\n" + extra, to: .arm64(.linux)) }
    }
}
