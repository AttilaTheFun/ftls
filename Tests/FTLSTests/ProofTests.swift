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

private func reviewed(_ policy: String) -> Compiler {
    Compiler(plugins: [RangeProofs(policy: SourceFile(name: "Rules", source: policy))])
}

@Test func externalProofPolicy() async throws {
    let policy = """
        prove clip(n: Int8 *) -> Int8 0...127
        prove use(x: Int8 *) -> Int8 0...63
        """
    let a = SourceFile(name: "A", source: "func clip(_ n: Int8) -> Int8 { if n < 0 { return 0 }; return n }")
    let b = SourceFile(name: "B", source: "func use(_ x: Int8) -> Int8 { clip(x) / 2 }")
    let compiler = reviewed(policy)
    let original = try Compiler().compile(sources: [b, a])
    let parallel = try await compiler.compileConcurrently(sources: [b, a])
    #expect(original.bytes == parallel.bytes)
    #expect(parallel.metrics.pluginChecks == 2)

    var session = compiler.makeSession()
    session.update(b)
    session.update(a)
    _ = try session.compile()
    for edit in ["", "func use(_ x: Int8) -> Int8 { 64 }", "func use(_ x: Int16) -> Int8 { 1 }",
                 "func use(_ x: Int8) -> Int16 { 1 }", "func use(_ n: Int8) -> Int8 { 1 }",
                 "// ftls:prove use(x: *) -> *\nfunc use(_ x: Int8) -> Int8 { 64 }"] {
        session.update(SourceFile(name: "B", source: edit))
        do {
            _ = try session.compile()
            Issue.record("policy silently bypassed")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == "Rules")
            #expect(issue.line == 2)
        }
        session.update(b)
        let restored = try session.compile()
        #expect(restored.bytes == original.bytes)
    }

    for invalid in [" ", "prove clip(n: *) -> *", "prove clip(n: Int8 *) -> Int8 *\nmalformed"] {
        #expect(throws: CompilerDiagnostic.self) { try reviewed(invalid).compile(clamped) }
    }
    // Inline contracts can depend on the policy, never the reverse.
    let call = SourceFile(name: "B", source: "// ftls:prove use(x: *) -> *\n" + b.source)
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(sources: [a, call]) }
    #expect(throws: CompilerDiagnostic.self) {
        try reviewed("prove use(x: Int8 *) -> Int8 *").compile(sources: [SourceFile(name: "A", source: clamped), b])
    }
    let mixed = try reviewed("prove clip(n: Int8 *) -> Int8 0...127").compile(sources: [call, a])
    #expect(mixed.metrics.pluginChecks == 2)
}

@Test func guardedDivision() throws {
    _ = try checked.compile("""
        // ftls:prove f(x: *) -> 0...255
        func f(_ x: UInt8) -> UInt8 { if x == 0 { return 0 }; return 255 / x }
        // ftls:prove g(x: *) -> *
        func g(_ x: Int64) -> Int64 { if -9223372036854775808 != x { return -x }; return 0 }
        """)
    #expect(throws: CompilerDiagnostic.self) {
        try checked.compile("""
            // ftls:prove f(x: *) -> 0...254
            func f(_ x: UInt8) -> UInt8 { if 0 != x { return 255 / x }; return 0 }
            """)
    }
}

@Test func compareRangeArithmeticWithInt8Oracle() throws {
    // Enumerate every pair of inputs in each rectangle independently of
    // the verifier's corner arithmetic. Include signed overflow and zero.
    let ranges: [ClosedRange<Int8>] = [-128 ... -124, -4 ... -1, -1...2, 1...5, 123...127]
    for lhs in ranges {
        for rhs in ranges {
            for op in ["+", "-", "*", "/"] {
                var lo = Int8.max, hi = Int8.min
                var trap = false
                for a in lhs {
                    for b in rhs {
                        let value: (partialValue: Int8, overflow: Bool)
                        switch op {
                        case "+": value = a.addingReportingOverflow(b)
                        case "-": value = a.subtractingReportingOverflow(b)
                        case "*": value = a.multipliedReportingOverflow(by: b)
                        default: value = a.dividedReportingOverflow(by: b)
                        }
                        trap = trap || value.overflow
                        lo = min(lo, value.partialValue)
                        hi = max(hi, value.partialValue)
                    }
                }
                let source = "func f(_ x: Int8, _ y: Int8) -> Int8 { x \(op) y }"
                let claim = "prove f(x: Int8 \(lhs), y: Int8 \(rhs)) -> Int8 "
                if trap {
                    #expect(throws: CompilerDiagnostic.self) { try reviewed(claim + "*").compile(source) }
                } else {
                    _ = try reviewed(claim + "\(lo)...\(hi)").compile(source)
                    if lo < hi {
                        #expect(throws: CompilerDiagnostic.self) {
                            try reviewed(claim + "\(lo)...\(hi - 1)").compile(source)
                        }
                    }
                }
            }
        }
    }
}

@Test func exactClampPolicy() throws {
    let base = "prove clamp(x: Int32 *) -> Int32 0...255"
    let policy = """
        \(base)
        case clamp(x: Int32 -2147483648...-1) -> Int32 0...0
        case clamp(x: Int32 0...255) -> Int32 == x
        case clamp(x: Int32 256...2147483647) -> Int32 255...255
        """
    let good = """
        func clamp(_ x: Int32) -> Int32 {
            if x < 0 { return 0 }
            if x > 255 { return 255 }
            return x
        }
        """
    let bad = [good.replacing("return 0", with: "return 1"),
               good.replacing("return x", with: "return 0"),
               good.replacing("return 255", with: "return 254")]
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        var session = reviewed(policy).makeSession()
        let expected = try Compiler().compile(good, to: target)
        for (i, source) in bad.enumerated() {
            _ = try reviewed(base).compile(source, to: target)
            session.update(SourceFile(name: "A", source: source))
            do {
                _ = try session.compile(to: target)
                Issue.record("accepted incorrect clamp behavior")
            } catch let issue as CompilerDiagnostic {
                #expect(issue.file == "Rules")
                #expect(issue.line == i + 2)
            }
            session.update(SourceFile(name: "A", source: good))
            let fixed = try session.compile(to: target)
            #expect(fixed.metrics.pluginChecks == 4)
            #expect(fixed.bytes == expected)
        }
    }
}

@Test func inputIdentitySurvivesOnlyUnchangedCopies() throws {
    let policy = """
        prove pick(x: Int8 *, y: Int8 *) -> Int8 *
        case pick(x: Int8 *, y: Int8 *) -> Int8 == x
        """
    let code = """
        func pick(_ x: Int8, _ y: Int8) -> Int8 {
            var a: Int8 = x
            var b: Int8 = a
            a = y
            if x < y { b = x }
            return b
        }
        """
    _ = try reviewed(policy).compile(code)
    for source in [code.replacing("return b", with: "return a"),
                   code.replacing("b = x", with: "b = a"),
                   code.replacing("b = x", with: "b = 0"),
                   code.replacing("return b", with: "return y")] {
        #expect(throws: CompilerDiagnostic.self) { try reviewed(policy).compile(source) }
    }
}

@Test func proofCasesAreLocal() throws {
    let code = "func f(_ x: Int8) -> Int8 { x }"
    let rule = "prove f(x: Int8 0...10) -> Int8 0...10"
    let example = "case f(x: Int8 0...0) -> Int8 0...0"
    for policy in [example, rule + "\ncase f(x: Int8 *) -> Int8 == x",
                   rule + "\ncase f(x: Int8 0...10) -> Int8 == y",
                   rule + "\ncase f(x: Int8 0...10) -> Int16 == x"] {
        #expect(throws: CompilerDiagnostic.self) { try reviewed(policy).compile(code) }
    }
    let valid = rule + "\n" + example
    _ = try reviewed(valid + "\nprove use() -> Int8 0...10")
        .compile(code + "\nfunc use() -> Int8 { f(9) }")
    #expect(throws: CompilerDiagnostic.self) {
        try reviewed(valid + "\nprove use() -> Int8 0...0")
            .compile(code + "\nfunc use() -> Int8 { f(9) }")
    }
}
