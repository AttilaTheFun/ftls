import FTLS
import Testing

private let fast = Compiler(configuration: .init(typeChecking: .fast))

// Swift 6.4.2 wasm32-wasip1, -Onone and -Osize. Each stock function
// returns the bitPattern of the Float, including signed zero and overflow.
@Test func wasmFloatLiteralBits() throws {
    let cases: [(String, UInt32)] = [
        ("1.0000000596046448", 0x3f80_0000),
        ("1.0000001788139343", 0x3f80_0002),
        ("1.000000059604644775390625", 0x3f80_0000),
        ("-1.0000000596046448", 0xbf80_0000),
        ("-1.0000001788139343", 0xbf80_0002),
        ("0.0", 0x0000_0000),
        ("-0.0", 0x8000_0000),
        ("-0", 0x0000_0000),
        ("0x1p-149", 0x0000_0001),
        ("-0x1p-149", 0x8000_0001),
        ("0x1.00000000000001p-150", 0x0000_0000),
        ("0x1.7fffffffffffffp-149", 0x0000_0002),
        ("0x1.fffffcp-127", 0x007f_ffff),
        ("0x1p-126", 0x0080_0000),
        ("0x1.fffffep127", 0x7f7f_ffff),
        ("-0x1.fffffep127", 0xff7f_ffff),
        ("3.4028234663852886e38", 0x7f7f_ffff),
        ("0x1.00000100000001p0", 0x3f80_0000),
        ("0x1.000002ffffffffp0", 0x3f80_0002),
        ("-0x1.0000_0100_0000_01p+0", 0xbf80_0000),
        ("1.401298464324817e-45", 0x0000_0001),
        ("18014399583223809", 0x5a80_0001),
        ("0x40000040000001", 0x5a80_0001),
        ("3.4028236e38", 0x7f80_0000),
        ("-0x1p+128", 0xff80_0000),
        ("-1e-60", 0x8000_0000),
        ("0x1.fffffeffffffffp+127", 0x7f80_0000),
        ("0x1.ffffffp127", 0x7f80_0000)
    ]
    for (text, expected) in cases {
        let bytes = try fast.compile("public func value() -> Float { \(text) }")
        let payload = withUnsafeBytes(of: expected.littleEndian) { Array($0) }
        #expect(bytes.contains([0x43] + payload), "wrong f32.const for \(text)")
    }
    let aggregate = try fast.compile("""
        struct Pair { var x: Float; var y: Float }
        public func aggregate() -> Float {
            let p: Pair = Pair(x: 1.0000000596046448, y: 0.0)
            return p.x
        }
        """)
    #expect(aggregate.contains([0x43, 0, 0, 0x80, 0x3f]))
}

@Test func booleanTupleSwitches() throws {
    let source = """
        public func pick(_ a: Bool, _ b: Bool) -> Int32 {
            let selected: Int32 = switch (a, b) {
            case (false, false): 10
            case (true, false), (false, true): 20
            case (true, true): 30
            }
            return selected
        }
        """
    _ = try Compiler().compile(source, to: .wasm)
    let inferred = source.replacingOccurrences(of: "selected: Int32", with: "selected")
        .replacingOccurrences(of: "-> Int32", with: "-> Int")
    for profile in [Configuration.TypeChecking.fast, .compatible] {
        _ = try Compiler(configuration: .init(typeChecking: profile)).compile(inferred, to: .arm64(.linux))
    }
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(configuration: .init(typeChecking: .explicit)).compile(inferred)
    }
    for (from, to) in [
        ("case (true, true): 30", ""),
        ("case (true, true): 30", "case (true, true) where b: 30"),
        ("case (true, true): 30", "case (true, true): false"),
        ("(true, true)", "(false, true)"),
        ("(true, true)", "(true, true, true)"),
        ("(true, true)", "(1, true)"),
        ("(a, b)", "(a, 1)"),
        ("(true, true)", "(true, b)"),
        ("case (true, true): 30", "case (true, true): return 30"),
    ] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(invalid, to: .wasm) }
    }
}

@Test(arguments: [
    "func f(_ n: Int) { while n > 0 { switch n { case 1: if n > 1 { break }; continue; default: break } } }",
    "struct A { private var x: Int }\nfunc f(_ a: A) -> Int { a.x }",
    "struct A { private var x: Int }\nfunc f() -> A { A(x: 1) }",
    "struct A { private static func hidden() -> Int { 2 } }\nfunc f() -> Int { A.hidden() }",
    "func f(_ x: Int = true) {}",
    "func f(_ x: Int = unknown) {}",
    "struct A { let x: Int; init(_ b: Bool) { if b { x = 1 }; x = 2 } }",
    "struct A { var x: Int }\nfunc f(_ x: A?, _ y: A?) -> Bool { x == y }",
    "struct A { var x: A }",
    "struct A { var x: B }\nstruct B { var x: A }",
    "struct A { var x: NoSuchType }",
    "struct A { var x, x: Int }",
    "struct A { var x: Int; init() {} }",
    "struct A { let x: Int; init() { self.x = x } }",
    "struct A { let x: Int; init() { x = 1; x = 2 } }",
    "struct A { var x: Int; init(_ b: Bool) { if b { x = 1 } } }",
    "struct A { var x: Int; func bad() { x = 1 } }",
    "struct A { let x: Int; mutating func bad() { x = 2 } }",
    "struct A { var x: Int; mutating func f() { x = 2 } }\nfunc g(_ a: A) { a.f() }",
    "struct A { var x: Int }\nfunc f() -> A { A(y: 2) }",
    "struct A { var x: Int }\nfunc f(_ a: A) -> Int { a.y }",
    "struct A { var x: Int }\nstruct B { var x: Int }\nfunc f(_ a: A) -> B { a }",
    "typealias A = B\ntypealias B = A",
    "func f(_ x: Float) {}\nfunc f(_ y: Float) {}",
    "func f(_ x: Float) {}\nfunc f(_ y: Double) {}\nfunc g() { f(1) }",
    "func f(a: Float) {}\nfunc g() { f(2) }",
    "func f() -> SIMD3<Float> { [1, 2] }",
    "func f(_ v: SIMD2<Float>) -> Float { v.z }",
    "func f(_ v: SIMD2<Float>) { v.x = 1 }",
    "func f(_ v: SIMD2<Float>) -> Float { v[1.0] }",
    "func f(_ v: SIMD2<Float>, _ w: SIMD3<Float>) -> SIMD2<Float> { v * w }",
    "func f() -> SIMD2<Int32> { SIMD2<Int32>(1, 2) + SIMD2<Int32>(3, 4) }",
    "func f(_ v: SIMD2<Float>) -> Float { v.sum()! }",
    "struct S { var x: Float; static func <+> (a: S, b: S) -> S { a } }",
    "func f(_ x: Int) -> Int { guard x > 0 else { x }; return x }",
])
func invalidValueProgram(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try fast.compile(source) }
}

@Test func layoutChangeInvalidatesProjections() throws {
    var session = fast.makeSession()
    let use = SourceFile(name: "Use", source: "func f(_ p: Pair) -> Int { p.x }")
    let first = SourceFile(name: "Type", source: "struct Pair { var x, y: Int }")
    let second = SourceFile(name: "Type", source: "struct Pair { var y, x: Int }")
    session.update(first)
    session.update(use)
    let initial = try session.compile()
    let same = try session.compile()
    #expect(same.metrics.functionsReused == 1)
    session.update(second)
    let changed = try session.compile()
    #expect(changed.metrics.functionsReused == 0)
    #expect(changed.bytes != initial.bytes)
    #expect(try changed.bytes == fast.compile(sources: [second, use]).bytes)
}

@Test func valuesAcrossFiles() throws {
    let declaration = SourceFile(name: "A", source: """
        struct Pair { var x, y: Float }
        extension Pair {
            init(_ x: Float, y: Float = 1) { self.x = x; self.y = y }
            func sum() -> Float { x + y }
        }
        """)
    let use = SourceFile(name: "B", source: """
        func f(_ x: Float) -> Float {
            var p: Pair = Pair(x)
            p.x *= 2
            return p.sum()
        }
        """)
    for target in [Target.wasm, .arm64(.macOS), .arm64(.linux)] {
        let bytes = try Compiler().compile(sources: [use, declaration], to: target).bytes
        #expect(try bytes == fast.compile(sources: [use, declaration], to: target).bytes)
    }
}

@Test func workerStackBounds() throws {
    let chain = Array(repeating: "1", count: 64).joined(separator: " + ")
    let rich = "struct S { let x: Int }\n"
    _ = try fast.compile(rich + "func sum() -> Int { \(chain) }")
    for prefix in ["", rich] {
        let calls = String(repeating: "f(", count: 100) + "1" + String(repeating: ")", count: 100)
        let input = prefix + "func f(_ x: Int) -> Int { x }\nfunc g() -> Int { \(calls) }"
        #expect(throws: CompilerDiagnostic.self) { try fast.compile(input) }
    }
}

@Test func packedInstructions() throws {
    let source = "func mul(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> { a * b }"
    let plain = Compiler(configuration: .init(optimize: false))
    let wasm = try Compiler().compile(source)
    let multiply: [UInt8] = [0xfd, 0xe6, 0x01]
    #expect(wasm.firstRange(of: multiply) != nil)
    #expect(try plain.compile(source).firstRange(of: multiply) == nil)
    func hasMultiply(_ bytes: [UInt8]) -> Bool {
        for i in stride(from: 0, through: bytes.count - 4, by: 4) {
            let low = UInt32(bytes[i]) | UInt32(bytes[i+1]) << 8
            let high = UInt32(bytes[i+2]) << 16 | UInt32(bytes[i+3]) << 24
            if (low | high) & 0xffe0fc00 == 0x6e20dc00 { return true }
        }
        return false
    }
    for target in [Target.arm64(.linux), .arm64(.macOS)] {
        #expect(try hasMultiply(Compiler().compile(source, to: target)))
        #expect(try !hasMultiply(plain.compile(source, to: target)))
    }
}

@Test(arguments: [
    "func f() { for i in 0..<4 { i = 1 } }",
    "func f() { for i in 0..<4 { }; let x: Int = i }",
    "func f() { for i in 0.5..<2.5 { } }",
    "func f(_ n: Int) { for i in n { } }",
    "func f(_ n: Int?) -> Int { n ?? true }",
    "func f(_ n: Int?) -> Int { n ?? 1.5 }",
])
func invalidRangesAndDefaults(_ input: String) {
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(input) }
}

@Test(arguments: [
    "func f() { break }",
    "func f(_ yes: Bool) { if yes { continue } }",
    "func f() { for i in 0..<2 { break outer } }",
    "func f() { while true { continue outer } }",
    "func f() -> Int { for i in 0..<2 { continue } }",
    "func f() -> Int { while true { break } }",
    "func f(_ n: Int) -> Int { let x: Int; for i in 0..<n { x = i; break }; return x }",
    "func f(_ b: Bool) -> Int { let x: Int; while b { x = 2; break }; return x }"
])
func rejectedLoopJumps(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source) }
}

@Test func optionalChainBoundaries() throws {
    let input = """
        struct Value { let amount: Int32 }
        struct Row { let value: Value? }
        func total(_ row: Row?) -> Int32 {
            let n: Int32 = row?.value?.amount ?? 10
            let m: Int32 = (row?.value)?.amount ?? 20
            return n + m
        }
        """
    for mode in [Configuration.TypeChecking.explicit, .fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode))
        for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
            _ = try compiler.compile(input, to: target)
        }
    }
}

@Test(arguments: [
    "func f(_ v: V) -> Int32? { v?.x }",
    "func f(_ v: V?) -> Int32 { v?.x }",
    "func f(_ v: V?) -> Int32? { v?.y }",
    "func f(_ v: V?) -> Int32? { v?.x?.x }",
    "func f(_ v: V?) -> Int32? { v?. }",
    "func f(_ v: V?) -> Int32? { v?[1] }",
    "func f(_ v: V?) -> Int32? { v? }",
    "func f(_ v: V?) { var a = v; a?.x = 2 }",
])
func invalidOptionalChains(_ body: String) {
    let source = "struct V { var x: Int32 }\n" + body
    #expect(throws: CompilerDiagnostic.self) { try fast.compile(source) }
}

@Test(arguments: [
    "enum E { case a(E) }",
    "enum E { case a(S) }\nstruct S { let value: E }",
    "enum E { case a(Unknown) }",
    "enum E { case a(Int32, Int32) }",
    "enum E { case a(value: Int32) }\nfunc f() -> E { .a(1) }",
    "enum E { case a(value: Int32) }\nfunc f() -> E { .a(wrong: 1) }",
    "enum E { case a(value: Int32) }\nfunc f(_ x: E) -> Int32 { switch x { case .a(other: let n): n } }",
    "enum E: CaseIterable { case a(Int32) }",
    "enum E: String { case a(Int32) }",
    "enum E { case a(Int32) }\nfunc f() -> E { .a }",
    "enum E { case a(Int32) }\nfunc f() -> E { .a(true) }",
    "enum E { case a(Int32) }\nfunc f() -> E { .a(value: 1) }",
    "enum E { case a(Int32) }\nfunc f(_ x: E) -> Bool { x == x }",
    "enum E { case a(Int32), b }\nfunc f(_ x: E) -> Int32 { switch x { case .a(let n): n } }",
    "enum E { case a(Int32), b }\nfunc f(_ x: E) -> Int32 { switch x { case .a(let n), .b: n } }",
    "enum E { case a(Int32) }\nfunc f(_ x: E) -> Int32 { if case .b(let n) = x { return n }; return 0 }",
    "enum E { case a(Int32) }\nfunc f(_ x: E) -> Int32 { if case .a(let n) = x { return n }; return n }",
    "enum E { case a }\nfunc f(_ x: E) -> Int32 { guard case .a(let n) = x else { return 0 }; return n }",
])
func unsupportedEnumPayloads(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try fast.compile(source + "\nfunc entry() -> Int32 { 0 }") }
}

@Test func enumPayloadBridge() throws {
    let source = """
        public enum Event: Equatable {
            case ready, waiting(String), stopped(String)
            public var label: String {
                switch self {
                case .ready: "ready"
                case let .waiting(detail): detail
                case .stopped(let reason): reason
                }
            }
            public var isReady: Bool { if case .ready = self { true } else { false } }
        }
        """
    let module = NativeModule("Events", runtime: true, enumBodies: true)
    let compiler = Compiler(module: module)
    for platform in [ARM64Platform.linux, .macOS] {
        var session = compiler.makeSession()
        session.update(SourceFile(name: "Event.swift", source: source))
        _ = try session.compile(to: .arm64(platform))
        let published = session.moduleInterface
        let api = try #require(published)
        #expect(api.exports.map(\.parameters) == [["Int32", "String"], ["Int32", "String"]])
        #expect(api.exports.map(\.result) == ["String", "Bool"])
        for extra in ["case quantity(Int)", "case note(String?)"] {
            let changed = "public enum Event { case value(String)\n\(extra)\npublic var ok: Bool { true } }"
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(changed, to: .arm64(platform)) }
        }
    }
}

@Test func payloadLayoutInvalidatesUnchangedCode() throws {
    var session = fast.makeSession()
    let file = SourceFile(name: "Use.swift", source: """
        func selected(_ x: Item) -> Int32 {
            switch x {
            case .ignored: 0
            case .value(let n): n
            }
        }
        """)
    session.update(file)
    for extra in ["Int32", "Int64", "Bool", "Int32"] {
        let declaration = SourceFile(name: "Item.swift", source: "enum Item { case ignored(\(extra)), value(Int32) }")
        session.update(declaration)
        let incremental = try session.compile()
        let clean = try fast.compile(sources: [file, declaration])
        #expect(incremental.bytes == clean.bytes)
        #expect(incremental.metrics.functionsReused == 0)
    }
}

@Test func repeatedEnumPayloadsShareLayout() throws {
    var source = "enum V0: Equatable { case x(Int32), y(Int32) }\n"
    for i in 1...15 {
        source += "enum V\(i): Equatable { case x(V\(i - 1)), y(V\(i - 1)) }\n"
    }
    source += "func compare(_ a: V15, _ b: V15) -> Bool { a == b }"
    for target in [Target.wasm, .arm64(.linux)] {
        let bytes = try fast.compile(source, to: target)
        #expect(bytes.count < 32768)
    }
}

@Test(arguments: [
    "struct S { let n: Int32; init(_ n: Int32) { return nil } }",
    "struct S { let n: Int32; init?(_ n: Int32) { if n < 0 { return nil } } }",
    "struct S { let n: Int32; init?(_ n: Int32) { self.n = n; return 0 } }",
    "struct S { let n: Int32; init?(_ n: Int32) { self.n = n }; init() { self.init(1) } }",
    "enum E { case a; init?(_ n: Int32) { switch n { case 0: self = .a; default: break } } }",
    "enum E { case a; init(_ n: Int32) { if n != 0 { self = .a } } }",
    "func f() throws -> Int32 { 1 }",
    "func f() -> Int32 { try g() }\nfunc g() -> Int32 { 1 }",
    "func f(_ x: Int32?) -> Int32 { while let value = x { break }; return value }",
])
func rejectInvalidInitializationOrEffect(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try fast.compile(source) }
}

@Test func failableInitializationOnWasm() throws {
    let source = """
        struct Box {
            let n: Int32
            init?(_ n: Int32) {
                guard n > 0 else { return nil }
                self.n = n
            }
        }
        func positive(_ n: Int32) -> Int32 { Box(n)?.n ?? 0 }
        """
    _ = try fast.compile(source)
}

@Test func overloadPrefersFailableConstructorResult() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible))
    _ = try compiler.compile("""
        struct Count {
            let n: Int32
            init?(_ n: Int32) { self.n = n }
        }
        func read(_ count: Count) -> Int32 { count.n }
        func read(_ count: Count?) -> Int32 { count?.n ?? 0 }
        func use(_ n: Int32) -> Int32 { read(Count(n)) }
        """)
}

@Test func fileBoundaries() throws {
    let source = SourceFile(name: "A.swift", source: """
        struct A {
            private var x: Int
            fileprivate func value() -> Int { x }
        }
        func allowed(_ a: A) -> Int { a.value() }
        """)
    _ = try fast.compile(sources: [source], to: .wasm)
    for body in ["extension A { func leak() -> Int { x } }", "func leak(_ a: A) -> Int { a.value() }"] {
        let other = SourceFile(name: "B.swift", source: body)
        #expect(throws: CompilerDiagnostic.self) { try fast.compile(sources: [source, other], to: .wasm) }
    }
}

@Test func literalFieldDefaults() throws {
    let source = """
        struct Flags {
            var on = true
            var n = 1
            init() {}
        }
        func sample() -> Int { let f = Flags(); return f.on ? f.n : 0 }
        """
    _ = try fast.compile(source)
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile("struct A { var on = true; init() {} }") }
}

@Test(arguments: [
    "enum A { case x(Int32) }\nfunc f(_ a: A) -> Int32 { switch a { case .x(let v) where v > 2: return v } }",
    "func f(_ n: Int) { for i in 0..<n where i { } }",
    "func f(_ n: Int) -> Int { switch n { case 2 where 3: return 1; default: return 0 } }",
])
func invalidWhereConditions(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try fast.compile(source) }
}

@Test(arguments: [
    "func f() -> (x: Int, x: Int) { (1, 2) }",
    "func f() -> (x: Bool, y: Int) { (1, 2) }",
    "func f(_ a: (x: Bool, y: Int)) -> Int { a.2 }",
    "struct Recursive { var contents: (n: Int, next: Recursive?) }",
    "typealias Bad = (x: Int, y: Bad)",
])
func rejectInvalidTuples(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try fast.compile(source) }
}

@Test func privateStructLookup() throws {
    let a = SourceFile(name: "A.swift", source: """
        private struct Cursor {
            var n: Int
            mutating func step() { n += 1 }
        }
        func one(_ i: Int) -> Int {
            var cursor = Cursor(n: i)
            cursor.step()
            return cursor.n
        }
        """)
    let b = SourceFile(name: "B.swift", source: """
        fileprivate struct Cursor {
            var valid: Bool
            func read() -> Int { valid ? 7 : 2 }
        }
        func two(_ i: Int) -> Int {
            let c = Cursor(valid: i > 0)
            return c.read()
        }
        """)
    for sources in [[a,b], [b,a]] {
        _ = try fast.compile(sources: sources, to: .wasm)
    }
    for body in [
        "func leak() -> Int { Cursor(n: 2).n }",
        "extension Cursor { func leak() -> Int { n } }",
        "struct Leak { var c: Cursor }",
        "func leak(_ c: Cursor?) -> Int { 1 }",
    ] {
        let other = SourceFile(name: "Other.swift", source: body)
        #expect(throws: CompilerDiagnostic.self) { try fast.compile(sources: [a,other], to: .wasm) }
    }
}

@Test func associatedLabelsByTag() throws {
    _ = try fast.compile("""
        enum E { case one(first: Int32), two(second: Int32), three(_: Int32) }
        func pick(_ n: Int32) -> E {
            if n == 1 { return .one(first: n) }
            if n == 2 { return .two(second: n) }
            return .three(n)
        }
        public func read(_ n: Int32) -> Int32 {
            switch pick(n) {
            case .one(first: let a): a
            case let .two(b): b
            case .three(let c): c
            }
        }
        """)
}

@Test func memberwiseStoredDefaults() throws {
    let type = SourceFile(name: "Panel.swift", source: """
        struct Panel {
            let base: Int32
            let border: Int32 = 2
            var width: Int32? = nil
            var height: Int32?
            var visible = true
            private var inset: Float = -1.5
            var depth: Double? = 2.75
        }
        """)
    let use = SourceFile(name: "Use.swift", source: """
        func measure(_ n: Int32) -> Int32 {
            let panel = Panel(base: n, height: 4, visible: false)
            return (panel.width ?? panel.base) + panel.border
        }
        """)
    for target in [Target.wasm, .arm64(.linux)] {
        var session = fast.makeSession()
        session.update(type)
        session.update(use)
        let first = try session.compile(to: target)
        let edit = SourceFile(name: type.name, source: type.source.replacingOccurrences(of: "= 2\n", with: "= 3\n"))
        session.update(edit)
        let second = try session.compile(to: target)
        #expect(first.bytes != second.bytes)
        #expect(second.metrics.functionsReused == 0)
        #expect(try second.bytes == fast.compile(sources: [edit, use], to: target).bytes)
    }
    for args in ["", "height: 1", "base: 2, border: 1", "base: 2, inset: 1",
                 "base: 1, height: 2, width: 3", "base: 2, height: false", "base: 2, width: 1, width: 2"] {
        let call = SourceFile(name: "Bad.swift", source: "func create() -> Panel { Panel(\(args)) }")
        #expect(throws: CompilerDiagnostic.self, "accepted \(args)") {
            try fast.compile(sources: [type, call], to: .wasm)
        }
    }
}

@Test func memberwiseDefaultChecking() throws {
    _ = try fast.compile("""
        struct Value { var x: Int32 = -3; var y: Int32; var z: Bool? = true }
        extension Value { init(_ value: Int32) { y = value } }
        func read() -> Int32 { Value(1).x + Value(y: 2).x }
        """)
    _ = try Compiler().compile("""
        struct Shape { let size: Double; var width: Double? = nil; var height: Double? = nil }
        func width(_ x: Double) -> Double {
            let shape: Shape = Shape(size: x, height: 5)
            return shape.width ?? shape.size
        }
        """)
    for field in ["var x: Int32 = true", "var x: Int32 = nil", "var x: Int32 = 2147483648",
                  "var x: Int32 = unknown", "var x: Bool = 1", "var x: Int32? = false"] {
        #expect(throws: CompilerDiagnostic.self) {
            try fast.compile("struct S { \(field) }\nfunc value() -> Int32 { 1 }")
        }
    }
    #expect(throws: CompilerDiagnostic.self) {
        try fast.compile("struct S { let x: Int32? }\nfunc value() -> S { S() }")
    }
}

@Test func checkedInlineArrays() throws {
    let values = Array(repeating: "1", count: 32).joined(separator: ",")
    let record = "struct Row { let id: Int; var active: Bool }\n"
    let source = record + """
        func f(_ n: Int) -> Int {
            var a: [Int] = [\(values)]
            var b = a
            b[n] += 1
            var rows: [Row] = []
            rows.append(Row(id: b[n], active: false))
            rows[0].active = true
            a[n] = rows[0].id
            return a[n]
        }
        """
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        _ = try fast.compile(source, to: target)
        for body in [
            "let a: [Int] = []; a.append(1)", "var a: [Int] = []; a.append(true)",
            "var a: [Int] = [\(values), 2]", "var a: [Int] = []; a[false] = 1",
            "var a: [Row] = []; a[0].id = 5", "var a: [Row] = []; a[0].active = 5",
            "let a: [Row] = []; a[0].active = true", "var a: [Row] = []; a[0] = 1",
            "var a: [Row] = []; a[0].missing = false", "var a: [[Int]] = []"
        ] {
            #expect(throws: CompilerDiagnostic.self, "\(body)") {
                try fast.compile(record + "func f() { \(body) }", to: target)
            }
        }
        let fields = (0..<9).map { "var a\($0): Int" }
        for n in [8, 9] {
            let test = "struct Wide { \(fields.prefix(n).joined(separator: "; ")) }\nfunc f(_ a: [Wide]) -> Int { a.count }"
            if n == 8 { _ = try fast.compile(test, to: target) }
            else { #expect(throws: CompilerDiagnostic.self) { try fast.compile(test, to: target) } }
        }
    }
}

@Test func boundedTupleArrays() throws {
    let source = """
        func pairs(_ n: Int) -> Int {
            var entries: [(code: Int, active: Bool)] = [(1, true)]
            entries.append((n, false))
            let old = entries
            entries[0] = (n, true)
            entries[1].active = true
            entries[1].0 += 2
            let saved = old[1]
            if saved.1 { return -1 }
            return entries[0].code + saved.code + entries[1].0
        }
        """
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        _ = try fast.compile(source, to: target)
        for body in [
            "var a: [(Int, Bool)] = [(1, 2)]",
            "var a: [(Int, Int)] = []; a.append((1, 2, 3))",
            "var a: [(Int, Int)] = []; a.append(1)",
            "var a: [(Int, Int)] = []; a[0].2 = 2",
            "var a: [(Int, Bool)] = []; a[0].1 = 0",
            "let a: [(Int, Int)] = [(0, 1)]; a[0].0 += 1",
            "var a: [(x: Int, x: Int)] = []",
            "var a: [(Int, Int?)] = []",
            "var a: [(Int, (Int, Int))] = []",
            "var a: [(Int, [Int])] = []",
            "var a: [(Int, Int, Int, Int, Int, Int, Int, Int, Int)] = []"
        ] {
            #expect(throws: CompilerDiagnostic.self, "\(body)") {
                try fast.compile("func f() { \(body) }", to: target)
            }
        }
        _ = try fast.compile("func width(_ a: [(Int, Int, Int, Int, Int, Int, Int, Int)]) -> Int { a.count }",
                             to: target)
    }
}

@Test func standaloneRowSearches() throws {
    let input = """
        struct Row { let id: Int; var value: Int; let active: Bool }
        func lookup(_ key: Int) -> Int {
            var rows: [Row] = [Row(id: 1, value: 5, active: true)]
            func matches(_ item: Row) -> Bool { item.id == key }
            let saved = rows.first(where: matches)
            rows[0].value = 42
            if rows.contains(where: { $0.active && $0.id == key }) {
                return saved?.value ?? 0
            }
            return rows.first { item in item.id == key }?.value ?? -1
        }
        func scalar(_ key: Int) -> Int {
            let values: [Int] = [1, 2]
            return values.first { $0 > key } ?? 0
        }
        """
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        _ = try fast.compile(input, to: target)
        for bad in [
            "a.first { $0 + 1 }", "a.contains(where: { $0 })", "a.first({ $0 > 0 })",
            "a.contains { a.append($0) }", "a.first { a.append($0) }",
            "a.first(where: wrong)", "a.contains(where: wrong)", "a.first { $0 > 0 }?.missing"
        ] {
            let source = """
                func f() {
                    var a: [Int] = [1]
                    func wrong(_ value: Int) -> Int { value }
                    let result = \(bad)
                }
                """
            #expect(throws: CompilerDiagnostic.self, "\(bad)") { try fast.compile(source, to: target) }
        }
    }
}

@Test func standaloneArrayPredicates() throws {
    let source = """
        struct Row { let id: Int; let shown: Bool }
        func update(_ id: Int) -> Int {
            var rows: [Row] = [Row(id: 3, shown: true)]
            var query = 0
            func matches(_ row: Row) -> Bool { row.id == query }
            query = id
            let next = Row(id: id, shown: false)
            if let i = rows.firstIndex(where: matches) { rows[i] = next }
            else { rows.append(next) }
            let original = rows
            rows.removeAll(where: { $0.id == id && !$0.shown })
            let shown = original.filter { row in row.shown }
            rows.removeAll { _ in false }
            return shown.count + rows.count
        }
        """
    let refusals = [
        ("func f(_ fn: @escaping (Int) -> Bool) {}", "escaping closures"),
        ("func f() -> (Int) -> Bool { return { $0 > 0 } }", "escaping closures"),
        ("func f() { let p = { x in x == 0 } }", "escaping closures"),
        ("func f() { func p(_ x: Int) -> Bool { x > 0 }; let q = p }", "escaping local functions"),
        ("func f() { var a: [Int] = [1]; a.removeAll { a.append($0) } }", "predicate cannot mutate"),
        ("func f() { var a: [Int] = [1]; let b = a.filter { a.append($0) } }", "predicate cannot mutate"),
        ("func f() { var a: [Int] = [1]; let i = a.firstIndex(where: { x in a[0] = x; return true }) }", "array mutation"),
        ("func f() { var a: [Int] = [1]; a.removeAll { $0 == a[0] } }", "overlapping access"),
        ("func f() { var a: [Int] = [1]; func p(_ x: Int) -> Bool { x == a[0] }; a.removeAll(where: p) }", "overlapping access"),
        ("func f() { var a: [Int] = [1]; func p(_ x: Int) -> Bool { a[0] = x; return true }; a.removeAll(where: p) }",
         "local helpers cannot mutate arrays"),
        ("func f() { let a: [Int] = [1]; a.removeAll { $0 == 1 } }", "mutable array"),
        ("func f() { var a: [Int] = []; let b = a.filter { $0 + 1 } }", "expected Bool"),
        ("func f() { var a: [Int] = []; func p(_ x: Int) -> Int { x }; let b = a.filter(p) }", "local predicate")
    ]
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        _ = try fast.compile(source, to: target)
        for (input, reason) in refusals {
            do {
                _ = try fast.compile(input, to: target)
                Issue.record("accepted \(input)")
            } catch let diagnostic as CompilerDiagnostic {
                #expect(diagnostic.message.contains(reason), "\(input) \(diagnostic.message)")
            }
        }
    }
}

@Test func isolationOnlyEdit() async throws {
    let plain = SourceFile(name: "Logic.swift", source: "func read() -> Int32 { 42 }")
    let isolated = SourceFile(name: plain.name, source: "// π\n@MainActor " + plain.source)
    let sibling = SourceFile(name: "Other.swift", source: "func other() -> Int32 { 0 }")
    let compiler = Compiler()
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        var session = compiler.makeSession()
        session.update(plain)
        let expected = try session.compile(to: target).bytes
        session.update(isolated)
        do {
            _ = try session.compile(to: target)
            Issue.record("reused the old function after adding @MainActor")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == plain.name && error.line == 2 && error.column == 1)
            #expect(error.message.contains("@MainActor isolation"))
        }
        #expect(throws: CompilerDiagnostic.self) { try session.typeCheck(for: target) }
        session.update(plain)
        let restored = try session.compile(to: target).bytes
        #expect(restored == expected)
        await #expect(throws: CompilerDiagnostic.self) {
            try await compiler.compileConcurrently(sources: [sibling, isolated], to: target)
        }
    }
    for source in ["@MainActor import Foundation", "@MainActor @MainActor struct A {}",
                   "@MainActor(unsafe) func f() {}", "@MainActor typealias X = Int"] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source) }
    }
}

@Test func checkMainAcrossFiles() async throws {
    let type = SourceFile(name: "Start.swift", source: "@main struct Start {}")
    let ext = SourceFile(name: "Run.swift", source: "extension Start { static func main() {} }")
    let other = SourceFile(name: "Other.swift", source: "@main enum Other { static func main() throws {} }")
    let free = SourceFile(name: "Free.swift", source: "func main() -> Int32 { 0 }")
    let unsupported = "@main entry point emission"
    let missing = "static func main() returning Void"
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        func refused(_ message: String, file: String, _ run: () throws -> Void) {
            do {
                try run()
                Issue.record("expected \(message)")
            } catch let diagnostic as CompilerDiagnostic {
                #expect(diagnostic.file == file)
                #expect(diagnostic.message.contains(message), "\(diagnostic)")
            } catch { Issue.record(error) }
        }
        var session = fast.makeSession()
        session.update(type)
        session.update(free)
        refused(missing, file: type.name) { _ = try session.compile(to: target) }
        session.update(ext)
        refused(unsupported, file: type.name) { _ = try session.typeCheck(for: target) }
        session.update(other)
        refused("only one @main", file: other.name) { _ = try session.compile(to: target) }
        session.remove(other.name)
        refused(unsupported, file: type.name) { _ = try session.compile(to: target) }
        session.remove(ext.name)
        refused(missing, file: type.name) { _ = try session.compile(to: target) }
        refused("unsupported @main conformance 'App'", file: "Input.swift") {
            _ = try fast.compile("@main struct Example: App {}", to: target)
        }
        for (body, reason) in [
            ("static func main() async {}", "async functions"),
            ("func main() {}", missing), ("static func main(_ n: Int = 1) {}", missing),
            ("static func main() -> Int { 1 }", missing), ("static func main() throws {}", unsupported),
            ("static func main() {}; static func main(_ n: Int) {}", unsupported),
            ("static func main() {}; static func main() {}", "ambiguous static main")
        ] {
            refused(reason, file: "Input.swift") {
                _ = try fast.compile("@main struct Start { \(body) }", to: target)
            }
        }
        await #expect(throws: CompilerDiagnostic.self) {
            try await fast.compileConcurrently(sources: [type, ext, other], to: target)
        }
    }
    #expect(throws: CompilerDiagnostic.self) { try fast.link(sources: [type, ext, free]) }
    #expect(throws: CompilerDiagnostic.self) { try fast.compileLinkInput(sources: [type, ext, free]) }
}

@Test func unresolvedObservationNeverEmits() async throws {
    let plain = SourceFile(name: "Model.swift", source: "func read() -> Int32 { 1 }")
    let model = "@Observable final class Model { @ObservationIgnored var n = 0 }"
    let annotated = SourceFile(name: plain.name, source: plain.source + "\n" + model)
    let collision = SourceFile(name: "Other.swift", source: "struct Observable {}")
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        var session = fast.makeSession()
        session.update(plain)
        let good = try session.compile(to: target).bytes
        session.update(annotated)
        do {
            _ = try session.compile(to: target)
            Issue.record("emitted a partial module")
        } catch let diagnostic as CompilerDiagnostic {
            #expect(diagnostic.line == 2 && diagnostic.column == 1)
            #expect(diagnostic.message.contains("cannot resolve macro '@Observable' by module"))
        }
        session.update(collision)
        #expect(throws: CompilerDiagnostic.self) { try session.typeCheck(for: target) }
        await #expect(throws: CompilerDiagnostic.self) {
            try await fast.compileConcurrently(sources: [collision, annotated], to: target)
        }
        session.remove(collision.name)
        session.update(plain)
        let restored = try session.compile(to: target).bytes
        #expect(restored == good)
    }
    #expect(throws: CompilerDiagnostic.self) { try fast.compileLinkInput(sources: [plain, collision, .init(name: "A.swift", source: model)]) }
}
