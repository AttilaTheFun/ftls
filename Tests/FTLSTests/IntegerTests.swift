import Foundation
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

// Removing a checked multiply should give exactly the wrapping object
// only when the product is known to fit. Use masks to exercise value IR.
@Test func boundedIntegerProducts() throws {
    let safe = [
        "func f(_ x: UInt8, _ y: UInt8) -> Int32 { Int32(x & 1) * Int32(y) }",
        "func f(_ x: Int8, _ y: Int8) -> Int8 { (x & 1) * (y & 127) }",
        "func f(_ x: UInt8, _ y: UInt8) -> UInt8 { (x & 15) * (y & 17) }",
        "func f(_ x: Int64, _ y: Int64) -> Int64 { (x & 0) * (y & 7) }",
    ]
    let checked = [
        "func f(_ x: UInt8, _ y: UInt8) -> UInt8 { (x & 16) * (y & 16) }",
        "func f(_ x: Int8, _ y: Int8) -> Int8 { (x & 16) * (y & 8) }",
        "func f(_ x: UInt64, _ y: UInt64) -> UInt64 { (x & 4294967296) * (y & 4294967296) }",
        "func f(_ x: Int64, _ y: Int64) -> Int64 { (x & -1) * (y & 2) }",
        "func f(_ x: UInt8, _ y: UInt8) -> UInt8 { var v: UInt8 = x & 1; if y > 0 { v = x }; return v * y }",
    ]
    let compiler = Compiler()
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        for source in safe + checked {
            let wrapping = source.replacingOccurrences(of: " * ", with: " &* ")
            let actual = try compiler.compile(source, to: target)
            let unchecked = try compiler.compile(wrapping, to: target)
            #expect((actual == unchecked) == safe.contains(source), "\(target) \(source)")
        }
    }
}

@Test func wasmTruncatingFloatConversions() throws {
    for mode in [Configuration.TypeChecking.explicit, .fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode))
        _ = try compiler.compile("func wrap(_ x: Float, _ period: Float) -> Float { Float(Int32(x / period)) }")
        for from in ["Float", "Double"] {
            for to in ["Int", "UInt", "Int32", "UInt32", "Int64", "UInt64"] {
                _ = try compiler.compile("func cast(_ x: \(from)) -> \(to) { \(to)(x) }")
            }
            for to in ["Int8", "UInt8", "Int16", "UInt16"] {
                #expect(throws: CompilerDiagnostic.self) {
                    try compiler.compile("func cast(_ x: \(from)) -> \(to) { \(to)(x) }")
                }
            }
        }
    }
}
