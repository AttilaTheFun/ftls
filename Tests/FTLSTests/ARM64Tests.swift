@testable import FTLS
import Testing

#if !arch(wasm32)
@Test func scaledStackWordOffsets() {
    #expect(ELFMetadata.stackWordOffset(0) == 0)
    #expect(ELFMetadata.stackWordOffset(1) == 0x400)
    #expect(ELFMetadata.stackWordOffset(4095) == 0x3ffc00)
    for slot in [-1, 4096, 4097, Int.max] {
        #expect(ELFMetadata.stackWordOffset(slot) == nil)
    }
}
#endif

@Test func targetSwitches() throws {
    let compiler = Compiler()
    let a = SourceFile(name: "a", source: "func f(_ n: Int32) -> Int32 { n + 1 }")
    let b = SourceFile(name: "b", source: "func g() -> Int32 { f(8) }")
    var session = compiler.makeSession()
    session.update(a)
    session.update(b)
    let targets: [Target] = [.wasm, .arm64(.macOS), .arm64(.linux), .wasm]
    for target in targets {
        let first = try session.compile(to: target)
        #expect(first.metrics.functionsReused == 0)
        let second = try session.compile(to: target)
        #expect(second.metrics.functionsReused == 2)
        #expect(first.bytes == second.bytes)
        #expect(try compiler.compile(sources: [a, b], to: target).bytes == first.bytes)
        switch target {
        case .wasm: #expect(first.bytes.starts(with: [0, 97, 115, 109]))
        case .arm64(.macOS): #expect(first.bytes.starts(with: [0xcf, 0xfa, 0xed, 0xfe]))
        case .arm64(.linux): #expect(first.bytes.starts(with: [127, 69, 76, 70]))
        }
    }
}

@Test(arguments: [ARM64Platform.linux, .macOS])
func relocationAfterEdit(_ platform: ARM64Platform) throws {
    let compiler = Compiler()
    var session = compiler.makeSession()
    let a = SourceFile(name: "a", source: "func f(_ n: Int32) -> Int32 { n * 2 }")
    let b = SourceFile(name: "b", source: "func g() -> Int32 { f(4) + f(5) }")
    session.update(a)
    session.update(b)
    let target = Target.arm64(platform)
    let first = try session.compile(to: target)
    let replacement = SourceFile(name: "a", source: "func f(_ n: Int32) -> Int32 { n + n + n + n }")
    session.update(replacement)
    let changed = try session.compile(to: target)
    #expect(changed.metrics.functionsReused == 1)
    #expect(changed.bytes != first.bytes)
    #expect(try compiler.compile(sources: [replacement, b], to: target).bytes == changed.bytes)
}

@Test func targetWordWidth() throws {
    let input = "func big() -> Int { 4294967296 }"
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(input) }
    _ = try Compiler().compile(input, to: .arm64(.macOS))
    _ = try Compiler().compile(input, to: .arm64(.linux))
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler().compile("func f(_ x: Int64) -> Int { x }", to: .arm64(.linux))
    }
}
