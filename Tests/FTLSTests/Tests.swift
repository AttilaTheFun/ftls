import FTLS
import Testing

@Test func moduleHeaderAndDeterminism() throws {
    let source = "func identity(_ n: Int32) -> Int32 { n }"
    let first = try Compiler().compile(source)
    #expect(first.starts(with: [0, 97, 115, 109, 1, 0, 0, 0]))
    #expect(try Compiler().compile(source) == first)
}

@Test func optimizerRemovesIdentities() throws {
    let source = "func f(_ x: Int32) -> Int32 { x + 0 }"
    let plain = try Compiler(configuration: .init(optimize: false)).compile(source)
    let optimized = try Compiler().compile(source)
    #expect(optimized.count < plain.count)
    #expect(try Compiler().compile("func f(_ x: Int32) -> Int32 { x }") == optimized)
}

@Test func sessionInvalidation() throws {
    var session = Compiler().makeSession()
    let caller = SourceFile(name: "A", source: "func g() -> Int32 { f() }")
    session.update(caller)
    session.update(SourceFile(name: "B", source: "func f() -> Int32 { 1 }"))
    let first = try session.compile()
    #expect(first.metrics.filesParsed == 2)
    session.update(caller)
    let second = try session.compile()
    #expect(second.metrics.filesParsed == 0)
    #expect(first.bytes == second.bytes)
    #expect(second.metrics.functionsReused == 2)
    session.update(SourceFile(name: "B", source: "func f() -> Int32 { 7 }"))
    let edit = try session.compile()
    #expect(edit.metrics.functionsReused == 1)
    #expect(edit.bytes != first.bytes)
    session.update(SourceFile(name: "B", source: "func f() -> Bool { true }"))
    do {
        _ = try session.compile()
        Issue.record("stale caller was accepted")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.file == "A")
    }
    session.update(SourceFile(name: "B", source: "func f() -> Int32 { 2 }"))
    let third = try session.compile()
    #expect(third.metrics.filesParsed == 1)
    #expect(third.bytes != first.bytes)
    session.remove("B")
    do {
        _ = try session.compile()
        Issue.record("removed callee was still visible")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.message.contains("unknown function"))
    }
}

@Test func structuredLocation() throws {
    let source = "func f() -> Int32 {\n    return missing\n}"
    do {
        _ = try Compiler().compile(source)
        Issue.record("missing diagnostic")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.line == 2)
        #expect(diagnostic.column == 12)
        #expect(diagnostic.offset == source.utf8.count - 9)
        #expect(diagnostic.message.contains("missing"))
    }
}

@Test(arguments: [
    "func f() -> Int8 { 128 }",
    "func f() -> UInt32 { -1 }",
    "func f() -> Int32 { 1.5 }",
    "func f() -> Bool { 0 }",
    "func f() -> Int32 { true }",
    "func f() -> Float { 1.0 % 1.0 }",
    "func f() -> Int32 { if true { return 1 } }",
    "func f() { let x: Int32 = 1; x = 2 }",
    "func f() { let x = 1 }",
    "func f() { var x: Int32 = 1; var x: Int32 = 2 }",
    "func f() { if 1 { return } }",
    "func f() { g() }",
    "func f() { f(1) }",
    "func f() { } \nfunc f() { }",
    "func f(_ x: Unknown) {}",
    "func f(_ x: Int32) { x = 2 }",
    "func f(_ x: Int32) -> Int64 { x + 1 }",
    "func f(_ x: Int32) { while true { let a: Int32 = x }; return a }",
    "func f() { return 2 }",
    "func f() -> Bool { true < false }",
    "func f( {",
    "struct X {}",
    "func g<T>(_ a: T) -> T { a }",
    "func f() { print(\"hi\") }",
    "func f() { let x: Int32 = 1 *** 2 }",
    "func f() { for i in 0..<5 where i > 0 {} }",
])
func invalidSource(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source) }
}

private struct AlternateParser: SourceParser {
    func parse(_ file: SourceFile) throws -> FileTree {
        throw file.error(0, "alternate parser called")
    }
}

@Test func injectedParser() throws {
    do {
        _ = try Compiler(parser: AlternateParser()).compile("")
        Issue.record("parser ignored")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.message == "alternate parser called")
    }
}

@Test func duplicateFile() {
    let file = SourceFile(name: "Test", source: "")
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(sources: [file, file]) }
}

@Test func indexChangesInvalidateCalls() throws {
    var session = Compiler().makeSession()
    let caller = SourceFile(name: "A", source: "func g() -> Int32 { f() }")
    let callee = SourceFile(name: "B", source: "func f() -> Int32 { 1 }")
    session.update(caller)
    session.update(callee)
    _ = try session.compile()
    let new = SourceFile(name: "B", source: "func h() -> Int32 { 2 }\nfunc f() -> Int32 { 1 }")
    session.update(new)
    let artifact = try session.compile()
    #expect(artifact.metrics.functionsReused == 0)
    #expect(try Compiler().compile(sources: [caller, new]).bytes == artifact.bytes)
}

@Test func deepExpression() throws {
    let terms = Array(repeating: "1", count: 1500).joined(separator: " + ")
    do {
        _ = try Compiler().compile("func deep() -> Int32 { \(terms) }")
        Issue.record("expected a depth diagnostic")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.message.contains("exceeds 64"))
    }
}

@Test func expressionAtLimit() throws {
    let terms = Array(repeating: "1", count: 64).joined(separator: " + ")
    _ = try Compiler().compile("func sum() -> Int32 { \(terms) }")
}

@Test(arguments: ["1 + missing", "f(2 * (1 + missing))", "1 *** 2", "f(2 * (1 *** 2))"])
func foldedLocation(_ expression: String) throws {
    let prefix = "func f(_ x: Int32) -> Int32 { x }\nfunc second() -> Int32 {\n"
    let line = "    return \(expression)"
    let source = prefix + line + "\n}"
    let token = expression.contains("missing") ? "missing" : "***"
    let column = line.utf8.distance(from: line.utf8.startIndex, to: line.firstRange(of: token)!.lowerBound)
    do {
        _ = try Compiler().compile(source)
        Issue.record("expected a diagnostic")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.line == 3)
        #expect(diagnostic.column == column + 1)
        #expect(diagnostic.offset == prefix.utf8.count + column)
        #expect(diagnostic.message.contains(token))
    }
}

@Test func commentVectorTailAndUnicodeLocation() throws {
    for size in 0...48 {
        let padding = String(repeating: "X", count: size)
        let start = "//\(padding)\r\nfunc λ() -> Int32 { /* one /* two */ */ return "
        do {
            _ = try Compiler().compile(start + "missing }")
            Issue.record("missing diagnostic")
        } catch let error as CompilerDiagnostic {
            #expect(error.offset == start.utf8.count)
            #expect(error.line == 2)
        }
    }
}

@Test(arguments: ["0b102", "1e+", "1.2.3", "0x1.2", "0o8", "1é", "0x", "1__a"])
func invalidNumber(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile("func f() -> Int32 { \(text) }") }
}

@Test func truncatedInput() {
    let sample = "func f(_ n: Int32) -> Int32 { if n > 1 { return n * f(n - 1) }; return 1 }"
    for end in 1..<sample.count {
        let prefix = String(sample.prefix(end))
        #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(prefix) }
    }
}

@Test func forwardInference() throws {
    let fast = Compiler(configuration: .init(typeChecking: .fast))
    let annotated = "func f(_ n: Int32) -> Bool { let x: Int32 = 2 * n; var b: Bool = x > 1; b = !b; return b }"
    let inferred = "func f(_ n: Int32) -> Bool { let x = 2 * n; var b = x > 1; b = !b; return b }"
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        #expect(try fast.compile(inferred, to: target) == Compiler().compile(annotated, to: target))
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(inferred) }
    #expect(throws: CompilerDiagnostic.self) { try fast.compile("func f() -> Int32 { let n = 1; return n }") }
    #expect(throws: CompilerDiagnostic.self) { try fast.compile("func f() { let n = f() }") }
}

@Test func reuseInsideEditedFile() throws {
    let source = """
        func f() -> Int32 { 4 }
        func χρήστης() -> Int32 { f() }
        func g() -> Int32 { χρήστης() + f() }
        """
    for target in [Target.wasm, .arm64(.macOS), .arm64(.linux)] {
        var session = Compiler().makeSession()
        session.update(SourceFile(name: "Data", source: source))
        _ = try session.compile(to: target)
        for (value, reused) in [("40000", 2), ("-1", 2), ("-1", 3), ("7", 2)] {
            let text = source.replacing("4", with: value)
            session.update(SourceFile(name: "Data", source: text))
            let edit = try session.compile(to: target)
            #expect(edit.metrics.functionsReused == reused)
            #expect(try edit.bytes == Compiler().compile(text, to: target))
        }
        session.update(SourceFile(name: "Data", source: source.replacing("4", with: "unknown")))
        do {
            _ = try session.compile(to: target)
            Issue.record("invalid edit reused stale code")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains("unknown"))
        }
        session.update(SourceFile(name: "Data", source: "// shifted\n" + source))
        let restored = try session.compile(to: target)
        #expect(restored.metrics.functionsReused == 2)
        #expect(try restored.bytes == Compiler().compile(source, to: target))
    }
}

@Test func publicFunctionSourceIdentity() throws {
    var session = Compiler().makeSession()
    let a = "public func f(_ n: Int32) -> Int32 { n }\nfunc g() -> Int32 { f(4) }"
    let b = "func f(_ n: Int32) -> Int32 { n }\n\n// new\nfunc g() -> Int32 { f(4) }"
    session.update(SourceFile(name: "Data", source: a))
    let first = try session.compile()
    session.update(SourceFile(name: "Data", source: b))
    let second = try session.compile()
    #expect(second.metrics.functionsReused == 2)
    #expect(second.bytes == first.bytes)
}
