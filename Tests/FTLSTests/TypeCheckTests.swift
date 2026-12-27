import FTLS
import Testing

@Test func checkBeforeEmission() throws {
    for runtime in [false, true] {
        let compiler = Compiler(module: NativeModule("Measures", runtime: runtime))
        var session = compiler.makeSession()
        let a = SourceFile(name: "A", source: "public func scale(_ x: Int) -> Int { x * 2 }")
        let b = SourceFile(name: "B", source: "public func use() -> Int { scale(10) }")
        let target = Target.arm64(.linux)
        session.update(a)
        session.update(b)
        let first = try session.typeCheck(for: target)
        #expect(first.metrics.filesParsed == 2 && first.metrics.functionsReused == 0)
        #expect(first.metrics.encodingNS == 0 && first.metrics.linkingNS == 0)
        #expect(first.declarationNames == [["scale"], ["use"]])
        #expect(session.moduleInterface == nil)
        do {
            try session.emitObjects { _, _ in Issue.record("unexpected object after a check") }
            Issue.record("expected missing assembly")
        } catch is CompilerDiagnostic {}
        let warm = try session.typeCheck(for: target)
        #expect(warm.metrics.filesParsed == 0 && warm.metrics.functionsReused == 2)
        let original = try session.compile(to: target)
        #expect(!original.bytes.isEmpty && original.metrics.filesParsed == 0)
        #expect(original.metrics.declarationsReused == 2 && original.metrics.functionsReused == 0)
        let symbols = try session.definitions()
        #expect(first.symbols == symbols)

        let edit = SourceFile(name: "A", source: "public func scale(_ x: Int) -> Int { x * 30 }")
        session.update(edit)
        let updated = try session.typeCheck(for: target)
        #expect(updated.metrics.filesParsed == 1 && updated.metrics.functionsReused == 1)
        #expect(session.moduleInterface == nil)
        let generated = try session.compile(to: target)
        #expect(try generated.bytes == compiler.compile(sources: [edit, b], to: target).bytes)
        #expect(generated.bytes != original.bytes)

        for change in ["public func scale(_ x: Int) -> Bool { x > 0 }",
                       "public func scale(_ x: Int) -> Int { missing }"] {
            session.update(SourceFile(name: "A", source: change))
            do {
                _ = try session.typeCheck(for: target)
                Issue.record("reused an invalid body")
            } catch is CompilerDiagnostic {}
        }
        session.update(a)
        let restored = try session.typeCheck(for: target)
        #expect(restored.metrics.functionsReused == 1)
        let rebuilt = try session.compile(to: target)
        #expect(rebuilt.bytes == original.bytes)
        session.remove("A")
        do {
            _ = try session.typeCheck(for: target)
            Issue.record("unresolved call after file removal")
        } catch is CompilerDiagnostic {}
    }
}

@Test func checkTargetAndPlugins() throws {
    var session = Compiler(plugins: [RangeProofs()]).makeSession()
    let text = "// ftls:prove clip(n: *) -> 0...127\nfunc clip(_ n: Int8) -> Int8 { if n < 0 { return 0 }; return n }"
    session.update(SourceFile(name: "Clip", source: text))
    for target in [Target.wasm, .arm64(.macOS), .arm64(.linux), .wasm] {
        let result = try session.typeCheck(for: target)
        #expect(result.metrics.pluginChecks == 1)
        #expect(result.metrics.functionsReused == 0 && result.metrics.encodingNS == 0)
        let cached = try session.typeCheck(for: target)
        #expect(cached.metrics.pluginChecks == 1 && cached.metrics.functionsReused == 1)
        let artifact = try session.compile(to: target)
        #expect(!artifact.bytes.isEmpty && artifact.metrics.filesParsed == 0)
    }
    session.update(SourceFile(name: "Clip", source: text.replacing("n < 0", with: "n > 0")))
    do {
        _ = try session.typeCheck()
        Issue.record("invalid proof after edit")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("cannot establish result"))
    }
}
