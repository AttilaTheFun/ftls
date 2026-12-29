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

@Test func batchAdapterIsEmittedOnceAcrossEditsAndChunks() async throws {
    let entry = SourceFile(name: "B", source: "func sampleV1(_ x: Float, _ y: Float) -> Float { sum(x, y) }")
    let compiler = Compiler(configuration: .init(wasmFuel: 100, wasmFloatBatch: sample))
    var session = compiler.makeSession()
    for op in ["+", "-", "*"] {
        let helper = SourceFile(name: "A", source: "func sum(_ x: Float, _ y: Float) -> Float { x \(op) y }")
        session.update(helper)
        if op == "+" { session.update(entry) }
        let files = [helper, entry]
        let expected = try compiler.compile(sources: files)
        let concurrent = try await compiler.compileConcurrently(sources: files)
        let cached = try session.compile()
        #expect(expected.metrics.pluginChecks == 1)
        #expect(cached.metrics.functions == 2)
        #expect(cached.metrics.functionsReused == (op == "+" ? 0 : 1))
        #expect(expected.bytes == concurrent.bytes)
        #expect(expected.bytes == cached.bytes)
    }
}

@Test func batchRejectsInvalidContracts() throws {
    let compiler = Compiler(configuration: .init(wasmFloatBatch: sample))
    let source = "func sampleV1(_ x: Float, _ y: Float) -> Float { x + y }"
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
    for invalid in [
        "func other() {}",
        "import Foundation\nfunc sampleV1(_ x: Float, _ y: Float) -> Float { sin(x) + y }",
        source + "\nfunc ftls_map1() {}",
        source + "\nfunc ftls_io1() {}",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid) }
    }
    for types: [WasmEntryPoint.Value] in [[], [.double], Array(repeating: .float, count: 17)] {
        let entry = WasmEntryPoint("sampleV1", parameters: types, result: .float)
        #expect(throws: CompilerDiagnostic.self) {
            try Compiler(configuration: .init(wasmFloatBatch: entry)).compile(source)
        }
    }
}

@Test func perCallFuelAcrossEditsAndChunks() async throws {
    let entry = SourceFile(name: "B", source: "func sampleV1(_ x: Float, _ y: Float) -> Float { sum(x, y) }")
    let compiler = Compiler(configuration: .init(wasmFuel: 2, wasmFuelPerCall: true), plugins: [sample])
    var session = compiler.makeSession()
    for op in ["+", "-", "*"] {
        let helper = SourceFile(name: "A", source: "func sum(_ x: Float, _ y: Float) -> Float { x \(op) y }")
        session.update(helper)
        if op == "+" { session.update(entry) }
        let files = [helper, entry]
        let fresh = try compiler.compile(sources: files)
        let concurrent = try await compiler.compileConcurrently(sources: files)
        let cached = try session.compile()
        #expect(cached.metrics.functions == 2)
        #expect(cached.metrics.functionsReused == (op == "+" ? 0 : 1))
        #expect(fresh.bytes == concurrent.bytes)
        #expect(fresh.bytes == cached.bytes)
        let cumulative = try Compiler(configuration: .init(wasmFuel: 2)).compile(sources: files)
        #expect(cumulative.bytes != fresh.bytes)
    }
}

@Test func perCallFuelRequiresStandaloneMeteredWasm() throws {
    let source = "func sampleV1(_ x: Float, _ y: Float) -> Float { x + y }"
    for configuration in [Configuration(wasmFuelPerCall: true),
                          Configuration(wasmFuel: 2, wasmFloatBatch: sample, wasmFuelPerCall: true)] {
        #expect(throws: CompilerDiagnostic.self) { try Compiler(configuration: configuration).compile(source) }
    }
    let compiler = Compiler(configuration: .init(wasmFuel: 2, wasmFuelPerCall: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile("import Foundation\nfunc sine(_ x: Float) -> Float { sin(x) }") }
}
