import Foundation
import FTLS
import Testing

@Test func nativeStrings() throws {
    let text = #"""
        public func starts(_ name: String) -> Bool {
            !name.isEmpty && name.hasPrefix("A") && !name.hasSuffix("β") && name.contains("-")
        }
        public func choose(_ a: String, _ b: String) -> String { a < b ? a : b }
        public func count(_ a: String) -> Int { a.count }
        public func symbol() -> String { "📱" }
        """#
    for platform in [ARM64Platform.linux, .macOS] {
        let module = NativeModule("TextTools", runtime: true)
        var session = Compiler(module: module).makeSession()
        session.update(SourceFile(name: "Text", source: text))
        _ = try session.compile(to: .arm64(platform))
        let snapshot = session.moduleInterface
        let api = try #require(snapshot)
        #expect(api.exports.map(\.result) == ["Bool", "String", "Int", "String"])
        #expect(try api.swiftDeclarations().contains("Swift.String"))
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(text) }
}

@Test(arguments: [
    #"public func f() -> String { "0123456789abcdef" }"#,
    #"public func f() -> String { "\n" }"#,
    #"public func f(_ x: Int) -> String { x }"#,
    #"public func f(_ x: String) -> Bool { x.hasPrefix(1) }"#,
    #"public func f(_ x: String, _ a: String, _ b: String, _ c: String, _ d: String) -> String { x }"#,
    "public func f(_ x: String) -> String { x }\npublic func g(_ x: String) -> String { f(x) }",
])
func rejectUnsafeStringCases(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(module: NativeModule("TextTools", runtime: true)).compile(text, to: .arm64(.linux))
    }
}

@Test func enumRawValueInvalidation() throws {
    let original = """
        public enum Status: String, CaseIterable {
            case idle, busy = "in-use"
            public var code: String { rawValue }
        }
        """
    let module = NativeModule("State", runtime: true, enumBodies: true)
    var session = Compiler(module: module).makeSession()
    session.update(SourceFile(name: "S", source: original))
    let first = try session.compile(to: .arm64(.linux))
    let change = original.replacingOccurrences(of: "in-use", with: "active")
    session.update(SourceFile(name: "S", source: change))
    let second = try session.compile(to: .arm64(.linux))
    #expect(second.metrics.functionsReused == 0)
    #expect(second.bytes != first.bytes)
    let clean = try Compiler(module: module).compile(change, to: .arm64(.linux))
    #expect(second.bytes == clean.bytes)
    let duplicate = original.replacingOccurrences(of: "in-use", with: "idle")
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(module: module).compile(duplicate, to: .arm64(.linux))
    }
}
