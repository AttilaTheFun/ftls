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
