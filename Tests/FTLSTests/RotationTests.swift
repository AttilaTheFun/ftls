import FTLS
import Testing

private let compiler = Compiler(configuration: .init(typeChecking: .fast))

@Test(arguments: [
    "func f(_ x: Float) -> Float { sin(x) }",
    "import Other\nfunc f() {}",
    "import Foundation\nfunc f(_ x: Double) -> Double { sin(x) }",
    "import Foundation\nfunc f(_ x: Float) -> Float { atan2(x) }",
    "import Foundation\nfunc f(_ x: Float) -> Float { sin(x) }\nfunc sinf() {}",
    "enum E { case a, a }",
    "enum E { case a(Int) }\nfunc f() -> E { .a() }",
    "enum E { case a, b }\nfunc f() -> E { .missing }",
    "enum E { case a, b }\nfunc f(_ x: E) -> Int { switch x { case .a: 1 } }",
    "enum E { case a, b }\nfunc f(_ x: E) -> Int { switch x { case .a: 1 case .a: 2 default: 3 } }",
    "func f() -> (Int, Float) { (1, true) }",
    "func f() -> (Int, Float) { (1, 2, 3) }",
    "func f(_ t: (Int, Float)) { let (x, y, z) = t }",
    "func f() -> Int { let n: Int; return n }",
    "func f() -> Int { let n: Int; n = 1; n = 2; return n }",
    "func f(_ x: Bool) -> Int { let n: Int; if x { n = 1 }; return n }",
    "func f(_ x: Bool) -> Int { let n: Int; if x { n = 1 }; n = 2; return n }",
    "func f(_ x: Bool) { let n: Int; while x { n = 1 } }",
    "func f() -> Int { let x: Int; func g() -> Int { x = 2; return x }; return x }",
    "func f() -> Int { func g() -> Int { return g() }; return g() }",
    "func f() -> Int { func g(_ n: Int) -> Int { return n }; return g() }",
])
func unsupportedRotationSyntax(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source) }
}

@Test(arguments: [
    "func f() -> Int { var n = 1; func g() -> Int { return n }; return g() }",
    "func f(_ x: Int) -> Int { var x = 2; func g() -> Int { return x }; return g() }",
])
func mutableScalarCaptures(_ source: String) throws {
    _ = try compiler.compile(source)
}

@Test func nestedScopeAndTuples() throws {
    let input = """
    struct S {
        enum Tag { case a, b }
        var tag: Tag
        var pair: (Int, Float) { switch tag { case .a: (1, 2) case .b: (3, 4) } }
    }
    func f(_ x: S) -> Int {
        let (n, _) = x.pair
        let k: Int
        if x.tag == .a { k = 2 } else { k = 3 }
        func g(_ i: Int) -> Int { return n * i + k }
        return g(g(n))
    }
    """
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        _ = try compiler.compile(input, to: target)
    }
}

@Test func narrowRuntimeImports() throws {
    let input = "import Foundation\nfunc f(_ x: Float) -> Float { sin(x) + cos(x) }"
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        let bytes = try compiler.compile(input, to: target)
        let output = String(decoding: bytes, as: UTF8.self)
        #expect(output.contains("sinf") && output.contains("cosf"))
        #expect(!output.contains("atan2f"))
        let plain = try compiler.compile("import Foundation\nfunc f() -> Int { 2 }", to: target)
        #expect(!String(decoding: plain, as: UTF8.self).contains("sinf"))
    }
}
