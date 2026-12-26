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
