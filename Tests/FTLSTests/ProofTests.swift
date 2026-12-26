import FTLS
import Testing

private let checked = Compiler(plugins: [RangeProofs()])

private let clamped = """
    // ftls:prove clip(n: *) -> 0...127
    func clip(_ n: Int8) -> Int8 {
        if n < 0 { return 0 }
        return n
    }
    """

@Test func proofIsErased() async throws {
    let file = SourceFile(name: "A", source: clamped)
    let call = SourceFile(name: "B", source: """
        // ftls:prove use(x: -80...80) -> 0...40
        func use(_ x: Int8) -> Int8 { clip(x) / 4 }
        """)
    for target in [Target.wasm, .arm64(.macOS), .arm64(.linux)] {
        let expected = try Compiler().compile(sources: [file, call], to: target)
        let result = try checked.compile(sources: [file, call], to: target)
        let parallel = try await checked.compileConcurrently(sources: [file, call], to: target)
        #expect(result.metrics.pluginChecks == 2)
        #expect(parallel.metrics.pluginChecks == 2)
        #expect(expected.bytes == result.bytes && parallel.bytes == result.bytes)
    }
}

@Test func proofAfterEdit() throws {
    var session = checked.makeSession()
    session.update(SourceFile(name: "A", source: clamped))
    let result = try session.compile()
    #expect(result.metrics.pluginChecks == 1)
    for source in [clamped.replacing("0...127", with: "0...126"),
                   clamped.replacing("n < 0", with: "n > 0")] {
        session.update(SourceFile(name: "A", source: source))
        do {
            _ = try session.compile()
            Issue.record("proof should have failed")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains("cannot establish result"))
            #expect(error.line == 1)
        }
    }
    session.update(SourceFile(name: "A", source: clamped))
    let edited = try session.compile()
    #expect(result.bytes == edited.bytes)
}

@Test(arguments: [
    "func f() -> Int { 1 }",
    "/* // ftls:prove f() -> 1...1 */\nfunc f() -> Int { 1 }",
    "// ftls:proove f() -> *\nfunc f() -> Int { 1 }",
    "// ftls:prove f() -> 2...1\nfunc f() -> Int { 1 }",
    "// ftls:prove f(x: 0...256) -> *\nfunc f(_ x: UInt8) -> UInt8 { x }",
    "// ftls:prove f(y: *) -> *\nfunc f(_ x: Int) -> Int { x }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int64) -> Int64 { -x }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int32) -> Int32 { x + 1 }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int8) -> Int8 { x / -1 }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int) -> Int { 4 / x }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int64) -> Int64 { x * x }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: UInt16) -> UInt16 { x - 1 }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int8) -> Int8 { x &+ 1 }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Float) -> Float { x }",
    "// ftls:prove f(x: *) -> *\nfunc f(_ x: Int) -> Int { while x > 0 { return x }; return 1 }",
    "// ftls:prove f() -> *\nfunc f() -> Int { f() }",
    "// ftls:prove f() -> *\n// ftls:prove f() -> *\nfunc f() -> Int { 0 }",
    "// ftls:prove unknown() -> *\nfunc f() -> Int { 0 }",
    "// ftls:prove f(x: 1...2) -> *\nfunc f(_ x: Int) -> Int { x }\n// ftls:prove g() -> *\nfunc g() -> Int { f(3) }",
])
func unproved(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) { try checked.compile(text) }
}

@Test func checkedPaths() throws {
    _ = try checked.compile("""
        // ftls:prove f(x: *) -> 0...9
        func f(_ x: Int64) -> Int64 {
            var a: Int64 = 0
            if 0 <= x {
                if x >= 10 { return 9 }
                a = x
            } else { a = 1 }
            return a
        }
        // ftls:prove g(n: -2...2, m: -3...4) -> -8...8
        func g(_ n: Int8, _ m: Int8) -> Int8 { n * m }
        // ftls:prove h(n: *) -> 0...255
        func h(_ n: UInt8) -> UInt8 {
            if n != 0 { return n }
            return 0
        }
        """)
}

@Test func proofUsesTargetWidth() throws {
    let input = "// ftls:prove f(x: 0...2147483647) -> *\nfunc f(_ x: Int) -> Int { x + 1 }"
    _ = try checked.compile(input, to: .arm64(.macOS))
    #expect(throws: CompilerDiagnostic.self) { try checked.compile(input) }
}

@Test(arguments: ["/// ftls:prove", "// FTLS:prove", "// FtLs : prove", "//// ftls:prove", "// ftls prove"])
func malformedClaimBesideValidClaim(_ prefix: String) throws {
    let input = clamped + "\n\(prefix) g(x: *) -> 0...1\nfunc g(_ x: Int8) -> Int8 { x }"
    _ = try Compiler().compile(input)
    do {
        _ = try checked.compile(input)
        Issue.record("ignored an apparent claim")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.message.contains("expected // ftls:prove"))
        #expect(diagnostic.line == 6)
    }
}

@Test func literalDomainEndpoints() throws {
    _ = try checked.compile("""
        // ftls:prove minByte() -> -128...-128
        func minByte() -> Int8 { -128 }
        // ftls:prove maxWord() -> 4294967295...4294967295
        func maxWord() -> UInt32 { 4294967295 }
        """)
}
