import FTLS
import Testing

@Test(arguments: [
    "func f(_ n: Int) -> Int { n >> 1 >> 1 }",
    "func f(_ n: Double) -> Double { n >> 1 }",
    "func f(_ n: Int) -> Int { n << 1.0 }",
    "func f(_ n: Int) -> Int { n ^ true }",
    "func f(_ n: Float) -> Float { ~n }",
    "func f(_ n: UInt8) -> UInt8 { n & 256 }",
    #"func f() -> UInt8 { UInt8(ascii: "λ") }"#,
    #"func f() -> UInt8 { UInt8(ascii: "AB") }"#,
    "func f(_ n: UInt8) -> UInt8 { switch n { case 7...2, 8: return 1 default: return 0 } }",
    "func f(_ n: UInt8) -> UInt8 { switch n { case 1, 2: return 1 } }",
    "func f(_ n: UInt8) -> UInt8 { switch n { case 1: continue default: return 0 } }",
    "func f(_ n: Int32) -> Int { switch n { case 0: break default: return 1 } }",
    "func f(_ n: Int32) { switch n { case 0: break } }",
    "func f(_ n: Int32) { switch n { case 0: break outer default: return 1 } }",
    "func f() { for i in stride(from: 0, through: 2, by: 0) {} }",
    "func f() { for i in stride(from: 0, through: 2, by: 2) {} }",
])
func rejectBadIntegerOperations(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(text) }
}

@Test func bitOperations() throws {
    let text = """
        func f(_ x: Int32, _ shift: UInt64) -> Int32 {
            var y: Int32 = x
            y ^= 3 << 2
            y <<= shift
            for i in stride(from: 5, to: -1, by: -1) { y &= ~(x >> i) }
            return y | (x << -1)
        }
        """
    for profile in [Configuration.TypeChecking.explicit, .fast, .compatible] {
        for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
            let bytes = try Compiler(configuration: .init(typeChecking: profile)).compile(text, to: target)
            #expect(!bytes.isEmpty)
        }
    }
}
