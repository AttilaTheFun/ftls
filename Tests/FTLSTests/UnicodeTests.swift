import FTLS
import Testing

@Test func scalarMembership() throws {
    let source = #"""
        public func matches(_ c: Unicode.Scalar) -> Bool {
            c == "_" || ("d"..."h").contains(c) || ("\u{1f600}"..<"\u{1f610}").contains(c)
        }
        public func code(_ c: Unicode.Scalar) -> UInt32 { c.value }
        public func inBounds(_ n: UInt8) -> Bool { (10...255).contains(n) }
        """#
    for optimize in [false, true] {
        let config = Configuration(optimize: optimize)
        _ = try Compiler(configuration: config).compile(source)
        for platform in [ARM64Platform.linux, .macOS] {
            _ = try Compiler(configuration: config, module: NativeModule("Predicates"))
                .compile(source, to: .arm64(platform))
        }
    }
}

@Test(arguments: [
    #""ab""#, #""""#, #""e\u{301}""#, #""\q""#, #""\u{}""#, #""\u{D800}""#,
    #""\u{110000}""#, #""\u{000000041}""#, #""\(1)""#, #""unfinished"#, "0", "true",
])
func invalidScalar(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler().compile("func bad() -> Unicode.Scalar { \(text) }")
    }
}

@Test(arguments: [
    "c + c", "c * c", "c == 97", "c == true", "(0...10).contains(c)", "(c...c).contains(0)",
])
func invalidScalarOperands(_ body: String) {
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler().compile("func bad(_ c: Unicode.Scalar) -> Bool { \(body) }")
    }
}

@Test(arguments: [
    #"func f(_ s: String) { s.unicodeScalars.append("a") }"#,
    #"func f() { var s = ""; s.unicodeScalars.append("xy") }"#,
    #"func f(_ x: UInt32) -> Unicode.Scalar { Unicode.Scalar(x) }"#,
    #"func f(_ x: UInt64) -> Unicode.Scalar? { Unicode.Scalar(x) }"#,
    #"func f() -> String { String(1.5, radix: 10) }"#,
    #"func f() -> String { String(true, radix: 2) }"#,
    #"func f(_ a: [Int]) { var s = ""; s.unicodeScalars.append(contentsOf: a[0..<1]) }"#,
    #"func f(_ a: [Int]) { for (x, y) in a { } }"#,
])
func invalidScalarViewOperations(_ source: String) {
    let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("Views", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
}
