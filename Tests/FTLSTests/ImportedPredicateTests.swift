import FTLS
import Foundation
import Testing

private let packet = """
    public struct Packet: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case notice, data, end }
        public var name: String
        public var kind: Kind
        public var messages: [String]
        public var hint: String?
        public var pinned: Bool

        public init(name: String, kind: Kind, messages: [String], hint: String?, pinned: Bool) {
            self.name = name
            self.kind = kind
            self.messages = messages
            self.hint = hint
            self.pinned = pinned
        }
    }
    """

private let predicate = """
    import StreamCore
    extension Packet {
        var isVisible: Bool {
            switch self.kind {
            case .data: !self.messages.isEmpty && (name.isEmpty || pinned)
            case .notice: !self.name.isEmpty
            case .end: false
            }
        }
    }
    """

private func provider(_ name: String, _ source: String = packet) throws -> ModuleInterface {
    var session = Compiler(module: NativeModule(name, runtime: true)).makeSession()
    session.update(SourceFile(name: "Packet.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let metadata = session.moduleInterface
    return try #require(metadata)
}

@Test func importedPredicateEdits() throws {
    let module = NativeModule("StreamUI", dependencies: [try provider("StreamCore")], runtime: true)
    let compiler = Compiler(module: module)
    var session = compiler.makeSession()
    let target = Target.arm64(.linux)
    func file(_ body: String) -> SourceFile { SourceFile(name: "Filter.swift", source: body) }
    let other = SourceFile(name: "Other.swift", source: "func answer() -> Int { 42 }")
    session.update(file(predicate))
    session.update(other)
    let original = try session.compile(to: target).bytes
    let symbol = "$s10StreamCore6PacketV0A2UIE9isVisibleSbvg"
    #expect(String(decoding: original, as: UTF8.self).contains(symbol))
    let metadata = session.moduleInterface
    let api = try #require(metadata)
    #expect(api.exports.isEmpty)
    #expect(try !api.swiftDeclarations().contains("Packet"))
    var primary = [UInt8]()
    try session.emitObjects { name, bytes in
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains(symbol) == (name == "Filter.swift"))
        if name == "Filter.swift" { primary = Array(bytes) }
    }
    #expect(!primary.isEmpty)
    let edited = file(predicate.replacingOccurrences(of: "case .end: false", with: "case .end: self.pinned"))
    session.update(edited)
    let after = try session.compile(to: target).bytes
    #expect(original != after)
    #expect(try after == compiler.compile(sources: [edited, other], to: target).bytes)
    session.update(file(predicate.replacingOccurrences(of: "case .end: false", with: "")))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    session.update(file(predicate))
    #expect(try session.compile(to: target).bytes == original)
    for value in ["self.pinned", "!messages.isEmpty", "name.isEmpty || !pinned",
                  "switch kind { case .data, .end: true; case .notice: false }"] {
        let test = file("import StreamCore\nextension Packet { var ready: Bool { \(value) } }")
        _ = try compiler.compile(sources: [test], to: target)
    }
}

@Test func importedPredicateRefusals() throws {
    let layout = try provider("StreamCore")
    func refuse(_ code: String, libraries: [ModuleInterface] = [layout], other: String = "",
                platform: ARM64Platform = .linux, runtime: Bool = true) {
        let compiler = Compiler(module: NativeModule("StreamUI", dependencies: libraries, runtime: runtime))
        var files = [SourceFile(name: "Filter.swift", source: code)]
        if !other.isEmpty { files.append(.init(name: "Other.swift", source: other)) }
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(sources: files, to: .arm64(platform)) }
    }
    for (from, to) in [
        ("import StreamCore", ""), ("var isVisible", "public var isVisible"),
        ("var isVisible", "private var isVisible"), ("var isVisible", "var name"),
        ("self.messages.isEmpty", "hint.isEmpty"), ("self.messages.isEmpty", "unknown.isEmpty"),
        ("self.messages.isEmpty", "pinned.isEmpty"), ("name.isEmpty", "name"),
        ("name.isEmpty", "name.count == 0"), ("switch self.kind", "switch self.name"),
        ("case .notice", "case .unknown"), ("case .end", "case .notice"),
        ("case .end", "default"), ("case .end: false", "case .end: true; case .end: false"),
        ("case .end: false", "case .end: return true"), ("!self.name.isEmpty", "process()"),
    ] {
        refuse(predicate.replacingOccurrences(of: from, with: to))
    }
    refuse(predicate, libraries: [])
    refuse(predicate, other: predicate)
    refuse(predicate, other: "struct Packet { let flag: Bool }")
    refuse(predicate, platform: .macOS)
    refuse(predicate, runtime: false)
    refuse("import Another\n" + predicate, libraries: [layout, try provider("Another")])
    let direct = try provider("StreamCore", """
        public struct Packet: Codable, Sendable {
            public var name: String
            public init(name: String) { self.name = name }
        }
        """)
    refuse("import StreamCore\nextension Packet { var ready: Bool { name.isEmpty } }", libraries: [direct])
}
