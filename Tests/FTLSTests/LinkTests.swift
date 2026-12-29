import FTLS
import Testing

private let host = SourceFile(name: "host", source: """
    func entry() -> Int32 { double(value()) }
    func other() -> Int32 { value() }
    func double(_ n: Int32) -> Int32 { n + n }
    """)

private func constant(_ text: String) -> SourceFile {
    SourceFile(name: "input", source: "func value() -> Int32 { \(text) }")
}

@Test func linkedEdits() throws {
    var session = Compiler().makeSession()
    session.update(host)
    session.update(constant("1"))
    let original = try session.link(entry: "entry")
    #expect(original.bytes.prefix(4).elementsEqual([127, 69, 76, 70]))
    #expect(original.bytes[16] == 2)
    // The freestanding ELF image has an RX load segment and an RW stack.
    #expect(original.bytes[56...57].elementsEqual([2, 0]))
    #expect(original.bytes[64...71].elementsEqual([1, 0, 0, 0, 5, 0, 0, 0]))
    #expect(original.bytes[120...127].elementsEqual([0x51, 0xe5, 0x74, 0x64, 6, 0, 0, 0]))
    #expect(original.metrics.functionsLinked == 4)
    #expect(original.metrics.relocationsApplied == 3)
    let same = try session.link(entry: "entry")
    #expect(same.bytes == original.bytes)
    #expect(same.metrics.functionsReused == 4)
    #expect(same.metrics.functionsLinked == 0)
    session.update(constant("2"))
    let edit = try session.link(entry: "entry")
    #expect(edit.bytes != original.bytes)
    #expect(edit.metrics.functionsReused == 3)
    #expect(edit.metrics.linkLayoutReused)
    #expect(edit.metrics.functionsLinked == 1)
    #expect(edit.metrics.relocationsApplied == 0)
    let another = try session.link(entry: "other")
    #expect(another.bytes != edit.bytes)
    #expect(!another.metrics.linkLayoutReused)
    #expect(another.metrics.functionsLinked == 0)
    #expect(try another.bytes == Compiler().link(sources: [host, constant("2")], entry: "other").bytes)

    // A larger slot moves later functions and invalidates all BL fixups.
    let larger = constant("double(double(double(11)))")
    session.update(larger)
    let changed = try session.link(entry: "entry")
    #expect(changed.metrics.functionsLinked == 4)
    #expect(try changed.bytes == Compiler().link(sources: [host, larger], entry: "entry").bytes)
    session.update(constant("1"))
    let restored = try session.link(entry: "entry")
    #expect(restored.bytes == original.bytes)
}

@Test func sparseLinkRecovery() throws {
    let compiler = Compiler()
    var session = compiler.makeSession()
    func caller(_ callee: String) -> SourceFile {
        SourceFile(name: "caller", source: "func main() -> Int32 { \(callee)() }")
    }
    let a = SourceFile(name: "a", source: "func a() -> Int32 { 0 }")
    let initial = caller("a")
    session.update(initial)
    session.update(a)
    session.update(constant("3"))
    let base = try session.link()
    session.update(caller("value"))
    session.update(constant("5"))
    let changed = try session.link()
    #expect(changed.metrics.linkLayoutReused)
    #expect(changed.metrics.functionsLinked == 2)
    #expect(changed.metrics.relocationsApplied == 1)
    #expect(try changed.bytes == compiler.link(sources: [caller("value"), a, constant("5")]).bytes)
    #expect(try base.bytes == compiler.link(sources: [initial, a, constant("3")]).bytes)

    // One file fits, another changes slot size. No partial update can
    // survive when all branch offsets must be recalculated.
    session.update(initial)
    let larger = constant("a() + a() + a()")
    session.update(larger)
    let grown = try session.link()
    #expect(!grown.metrics.linkLayoutReused)
    #expect(grown.metrics.functionsLinked == 3)
    #expect(try grown.bytes == compiler.link(sources: [initial, a, larger]).bytes)

    session.update(caller("value"))
    session.update(constant("missing"))
    do {
        _ = try session.link()
        Issue.record("undefined local accepted")
    } catch is CompilerDiagnostic {}
    session.update(larger)
    let repaired = try session.link()
    #expect(try repaired.bytes == compiler.link(sources: [caller("value"), a, larger]).bytes)
    session.update(initial)
    #expect(try session.link().bytes == grown.bytes)
}

@Test func executableAndObjectCaches() throws {
    let source = SourceFile(name: "a", source: """
        struct Box { let x: Int32 }
        func main() -> Int32 { Box(x: 4).x }
        """)
    let compiler = Compiler()
    var session = compiler.makeSession()
    session.update(source)
    let program = try session.link()
    let module = try session.compile(to: .arm64(.linux))
    #expect(program.bytes[16] == 2)
    #expect(module.bytes[16] == 1)
    #expect(try module.bytes == compiler.compile(sources: [source], to: .arm64(.linux)).bytes)
    let again = try session.link()
    #expect(again.bytes == program.bytes)
    #expect(again.metrics.functionsReused == 1)
}

@Test func linkerRecovery() throws {
    let compiler = Compiler()
    var session = compiler.makeSession()
    session.update(host)
    session.update(constant("6"))
    _ = try session.link(entry: "entry")
    session.update(constant("7"))
    session.update(SourceFile(name: "bad", source: "func fail() -> Int32 { missing }"))
    do {
        _ = try session.link(entry: "entry")
        Issue.record("bad source accepted")
    } catch is CompilerDiagnostic {}
    session.remove("bad")
    let recovered = try session.link(entry: "entry")
    #expect(try recovered.bytes == compiler.link(sources: [host, constant("7")], entry: "entry").bytes)
}

@Test(arguments: [
    "func f() -> Int32 { 1 }",
    "func main(_ n: Int32) -> Int32 { n }",
    "func main() -> UInt32 { 0 }",
    "struct S { var n: Int32 }\nfunc main() -> S { S(n: 0) }",
    "import Foundation\nfunc f(_ x: Float) -> Float { sin(x) }\nfunc main() -> Int32 { 0 }",
])
func invalidEntry(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler().link(sources: [SourceFile(name: "a", source: text)])
    }
}

@Test func serializedLinkInput() throws {
    let sources = [host, constant("11")]
    let compiler = Compiler()
    let input = try compiler.compileLinkInput(sources: sources).bytes
    for entry in ["entry", "other"] {
        let linked = try input.withUnsafeBytes { try LinkInput.link($0, entry: entry) }
        #expect(try linked.bytes == compiler.link(sources: sources, entry: entry).bytes)
        #expect(linked.metrics.relocationsApplied == 3)
    }
    #expect(throws: CompilerDiagnostic.self) {
        try input.withUnsafeBytes { try LinkInput.link($0, entry: "missing") }
    }
    for count in 0..<input.count {
        let short = Array(input.prefix(count))
        #expect(throws: CompilerDiagnostic.self) {
            try short.withUnsafeBytes { try LinkInput.link($0, entry: "entry") }
        }
    }
    // Corrupt a name other than the one we select. Looking up the damaged
    // name itself would also fail if the decoder silently replaced its bytes.
    var malformed = input
    malformed[24] = 0xff
    #expect(throws: CompilerDiagnostic.self) {
        try malformed.withUnsafeBytes { try LinkInput.link($0, entry: "other") }
    }
    // Magic, version, count, first function size, name length, call count,
    // first call offset and first target. First entry name has five bytes.
    for offset in [0, 4, 8, 12, 16, 20, 29, 33] {
        var invalid = input
        for i in offset..<(offset + 4) { invalid[i] = 255 }
        #expect(throws: CompilerDiagnostic.self) {
            try invalid.withUnsafeBytes { try LinkInput.link($0, entry: "entry") }
        }
    }
}
