import FTLS
import Testing

private let sample = WasmEntryPoint("sampleV1", parameters: [.float, .float], result: .float)

@Test func wasmContractSurvivesBadEdits() throws {
    let compiler = Compiler(configuration: .init(wasmFuel: 100), plugins: [sample])
    let original = "func sampleV1(_ x: Float, _ y: Float) -> Float { x + y }"
    let baseline = try compiler.compile(original)
    var session = compiler.makeSession()
    for invalid in [
        "func sampleV2(_ x: Float, _ y: Float) -> Float { x + y }",
        "func sampleV1(_ x: Float, _ y: Float) -> Double { 1.0 }",
        "func sampleV1(_ x: Float, _ y: Double) -> Float { x }",
        "struct Pair { let x: Float; let y: Float }\nfunc sampleV1(_ p: Pair) -> Float { p.x }",
    ] {
        session.update(SourceFile(name: "Sample.swift", source: invalid))
        do {
            _ = try session.compile()
            Issue.record("accepted incompatible replacement")
        } catch let diagnostic as CompilerDiagnostic {
            #expect(diagnostic.message.contains("sampleV1"))
        }
        session.update(SourceFile(name: "Sample.swift", source: original))
        #expect(try session.compile().bytes == baseline)
    }
}

@Test func wasmFuelIsStableAcrossCompilationModes() async throws {
    let files = [
        SourceFile(name: "A", source: "func sum(_ x: Float, _ y: Float) -> Float { x + y }"),
        SourceFile(name: "B", source: "func sampleV1(_ x: Float, _ y: Float) -> Float { sum(x, y) }"),
    ]
    let plain = try Compiler().compile(sources: files)
    for limit in [UInt32(0), 1, 127, 128, 32768, UInt32.max] {
        let compiler = Compiler(configuration: .init(wasmFuel: limit), plugins: [sample])
        let expected = try compiler.compile(sources: files)
        #expect(expected.bytes != plain.bytes)
        #expect(expected.metrics.pluginChecks == 1)
        let parallel = try await compiler.compileConcurrently(sources: files)
        #expect(parallel.bytes == expected.bytes)
        var session = compiler.makeSession()
        for file in files { session.update(file) }
        #expect(try session.compile().bytes == expected.bytes)
        let edited = SourceFile(name: "A", source: "func sum(_ x: Float, _ y: Float) -> Float { x - y }")
        session.update(edited)
        let edit = try session.compile()
        #expect(edit.metrics.functionsReused == 1)
        #expect(try edit.bytes == compiler.compile(sources: [edited, files[1]]).bytes)
    }
}

@Test func standaloneEntryRejectsHostImports() throws {
    let source = "import Foundation\nfunc sampleV1(_ x: Float, _ y: Float) -> Float { sin(x) + y }"
    _ = try Compiler().compile(source)
    do {
        _ = try Compiler(plugins: [sample]).compile(source)
        Issue.record("accepted an imported host call")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("cannot import 'sinf'"))
    }
}
