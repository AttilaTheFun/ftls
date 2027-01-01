import FTLS
import Testing

private let targets: [Target] = [.wasm, .arm64(.linux), .arm64(.macOS)]

@Test func inlineDependencies() throws {
    let a = """
        struct Box { var x: Float }
        func leaf(_ a: Box) -> Float { a.x * 2 }
        func twice(_ a: Box) -> Float { leaf(a) * 2 }
        """
    let b = """
        func next(_ a: Box) -> Float { twice(a) + 1 }
        func other(_ x: Float) -> Float { x }
        """
    for optimize in [false, true] {
        let compiler = Compiler(configuration: .init(optimize: optimize))
        var session = compiler.makeSession()
        let caller = SourceFile(name: "B", source: b)
        for target in targets {
            let input = SourceFile(name: "A", source: a)
            session.update(input)
            session.update(caller)
            let original = try session.compile(to: target)
            #expect(original.metrics.functionsReused == 0)
            for value in ["3", "4.5", "2"] {
                let file = SourceFile(name: "A", source: a.replacing("a.x * 2", with: "a.x * \(value)"))
                session.update(file)
                let update = try session.compile(to: target)
                #expect(update.metrics.functionsReused == (optimize ? 1 : 3))
                #expect(try update.bytes == compiler.compile(sources: [file, caller], to: target).bytes)
                #expect((update.bytes == original.bytes) == (value == "2"))
            }
            // A change to a caller must see all unchanged leaves again.
            let edit = SourceFile(name: "B", source: b.replacing("+ 1", with: "- 5"))
            session.update(edit)
            let result = try session.compile(to: target)
            #expect(result.metrics.functionsReused == 3)
            #expect(try result.bytes == compiler.compile(sources: [input, edit], to: target).bytes)
        }
    }
}

@Test func invalidatingValueEdits() throws {
    let compiler = Compiler()
    let source = """
        import Foundation
        enum E { case x, y }
        func f(_ x: Float = 1) -> Float { sin(x) }
        func g(_ e: E) -> Float { e == .x ? f() : 0 }
        """
    for target in targets {
        var session = compiler.makeSession()
        for text in [source, source.replacing("sin", with: "cos"),
                     source.replacing("= 1", with: "= 2"), source.replacing("x, y", with: "y, x")] {
            session.update(SourceFile(name: "A", source: text))
            let result = try session.compile(to: target)
            #expect(result.metrics.functionsReused == 0)
            #expect(try result.bytes == compiler.compile(text, to: target))
        }
        session.update(SourceFile(name: "A", source: source.replacing("sin(x)", with: "missing")))
        do {
            _ = try session.compile(to: target)
            Issue.record("invalid edit ignored")
        } catch is CompilerDiagnostic {}
        session.update(SourceFile(name: "A", source: source))
        let restored = try session.compile(to: target)
        #expect(try restored.bytes == compiler.compile(source, to: target))
    }
}

@Test func changingInliningEligibility() throws {
    let compiler = Compiler()
    let source = """
        struct S { var n: Int }
        func select(_ a: S) -> Int { if a.n > 0 { return a.n }; return 0 }
        func uses(_ a: S) -> Int { select(a) + 1 }
        func identity(_ s: S) -> S { s }
        """
    let leaf = source.replacing("if a.n > 0 { return a.n }; return 0", with: "a.n")
    for target in targets {
        var session = compiler.makeSession()
        for text in [source, leaf, source] {
            session.update(SourceFile(name: "A", source: text))
            let result = try session.compile(to: target)
            #expect(try result.bytes == compiler.compile(text, to: target))
        }
    }
}

@Test func scalarIndexEdits() throws {
    let compiler = Compiler()
    var session = compiler.makeSession()
    let caller = SourceFile(name: "B", source: "func use() -> Int { f(4) }")
    let head = "func other() -> Int { 1 }"
    let tail = "func f(_ x: Int) -> Int { x }"
    let original = head + "\n" + tail
    for target in targets {
        let first = SourceFile(name: "A", source: original)
        session.update(first)
        session.update(caller)
        let initial = try session.compile(to: target)
        #expect(initial.metrics.declarationsReused == 0)
        let edited = SourceFile(name: "A", source: """
            func other() -> Int { 1 + 2 + 3 }
            func f(_ y: Int) -> Int { y + other() }
            """)
        session.update(edited)
        let result = try session.compile(to: target)
        #expect(result.metrics.declarationsReused == 1)
        #expect(result.metrics.functionsReused == 1)
        #expect(try result.bytes == compiler.compile(sources: [edited, caller], to: target).bytes)

        for change in ["func f(_ x: Int) -> Bool { true }", "func f(label x: Int) -> Int { x }",
                       "func f(_ x: Int) -> Int { missing }", head] {
            session.update(SourceFile(name: "A", source: head + "\n" + change))
            do {
                _ = try session.compile(to: target)
                Issue.record("stale index accepted \(change)")
            } catch is CompilerDiagnostic {}
            session.update(first)
            let restored = try session.compile(to: target)
            #expect(restored.bytes == initial.bytes)
        }

        session.update(SourceFile(name: "A", source: head))
        session.update(SourceFile(name: "B", source: tail + "\n" + caller.source))
        let moved = try session.compile(to: target)
        #expect(moved.bytes == initial.bytes)
        session.remove("A")
        session.update(caller)
        session.update(first)
        let reordered = try session.compile(to: target)
        #expect(try reordered.bytes == compiler.compile(sources: [caller, first], to: target).bytes)
        session.remove("B")
    }
}

@Test func wasmExportSpelling() throws {
    var session = Compiler().makeSession()
    var original: [UInt8]?
    for name in ["é", "è", "é", "e\u{301}", "é"] {
        let code = "func \(name)() -> Int32 { 1 }"
        session.update(SourceFile(name: "A", source: code))
        // Keep the decomposed edit in the sequence. Until names are
        // byte-keyed it must be refused even on an export with no calls.
        if name.utf8.elementsEqual("e\u{301}".utf8) {
            #expect(throws: CompilerDiagnostic.self) { try session.compile() }
            #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(code) }
            continue
        }
        let artifact = try session.compile()
        #expect(try artifact.bytes == Compiler().compile(code))
        if let original {
            #expect((original == artifact.bytes) == (name == "é"))
        } else {
            original = artifact.bytes
        }
    }
}

private struct NoBodyRanges: SourceParser {
    func parse(_ file: SourceFile) throws -> FileTree {
        var tree = try NativeParser().parse(file)
        tree.functions = tree.functions.map {
            Function(name: $0.name, offset: $0.offset, parameters: $0.parameters, result: $0.result,
                     body: $0.body, owner: $0.owner, kind: $0.kind)
        }
        return tree
    }
}

@Test func indexRefreshWithoutBodyRanges() throws {
    let compiler = Compiler(parser: NoBodyRanges())
    var session = compiler.makeSession()
    let other = SourceFile(name: "B", source: "func g() -> Int32 { f() }")
    session.update(other)
    for text in ["1", "1 + 2", "3"] {
        let source = SourceFile(name: "A", source:
            "func first() -> Int32 { \(text) }\nfunc f() -> Int32 { first() }")
        session.update(source)
        let result = try session.compile()
        #expect(result.metrics.declarationsReused == (text == "1" ? 0 : 1))
        #expect(result.metrics.functionsReused == (text == "1" ? 0 : 1))
        #expect(try result.bytes == compiler.compile(sources: [other, source]).bytes)
    }
}

@Test func patchingARM64Objects() throws {
    let compiler = Compiler()
    func a(_ literal: String) -> SourceFile {
        SourceFile(name: "A", source: "func first() -> Int32 { \(literal) }\nfunc second() -> Int32 { 3 }")
    }
    func b(_ expression: String) -> SourceFile {
        SourceFile(name: "B", source: "func call() -> Int32 { \(expression) }")
    }
    let tail = SourceFile(name: "C", source: "func last() -> Int32 { call() }")
    for target in [Target.arm64(.linux), .arm64(.macOS)] {
        var session = compiler.makeSession()
        session.update(a("1"))
        session.update(b("first()"))
        session.update(tail)
        let original = try session.compile(to: target)
        for (x, y, patch) in [
            ("2", "first()", true),
            ("4", "second()", false), // same size, different relocation
            ("777777", "second()", false), // larger immediate moves later text
            ("777778", "second()", true),
            ("3", "first() + second()", false),
            ("1", "first()", false)
        ] {
            session.update(a(x))
            session.update(b(y))
            let result = try session.compile(to: target)
            #expect(result.metrics.objectLayoutReused == patch)
            #expect(try result.bytes == compiler.compile(sources: [a(x), b(y), tail], to: target).bytes)
            #expect((result.bytes == original.bytes) == (x == "1"))
        }
        // The first file has already changed when the second fails.
        session.update(a("5"))
        session.update(b("missing()"))
        do {
            _ = try session.compile(to: target)
            Issue.record("accepted invalid edit")
        } catch is CompilerDiagnostic {}
        session.update(b("first()"))
        let recovered = try session.compile(to: target)
        #expect(try recovered.bytes == compiler.compile(sources: [a("5"), b("first()"), tail], to: target).bytes)
        #expect(try original.bytes == compiler.compile(sources: [a("1"), b("first()"), tail], to: target).bytes)
    }
}
