import FTLS
import Testing

@Test func parallelEmission() async throws {
    let files = (0..<13).map { i in
        let value = i > 0 ? "f\(i - 1)(n) &+ \(i)" : "n"
        return SourceFile(name: "F\(i)", source: "func f\(i)(_ n: Int32) -> Int32 { \(value) }")
    }
    let joined = SourceFile(name: "all", source: files.map(\.source).joined(separator: "\n"))
    let compiler = Compiler()
    for target in [Target.wasm, .arm64(.macOS), .arm64(.linux)] {
        let baseline = try compiler.compile(sources: files, to: target)
        for jobs in [1, 2, 4, 17] {
            let result = try await compiler.compileConcurrently(sources: files, to: target, parallelism: jobs)
            #expect(result.bytes == baseline.bytes)
            #expect(result.metrics.functions == 13)
            #expect(result.metrics.filesParsed == 13)
            let single = try await compiler.compileConcurrently(sources: [joined], to: target, parallelism: jobs)
            #expect(single.bytes == baseline.bytes)
        }
    }
}

@Test func parallelValues() async throws {
    let files = [SourceFile(name: "U", source: "func f(_ s: S) -> Float { s.x }"),
                 SourceFile(name: "S", source: "struct S { var x: Float }")]
    let compiler = Compiler()
    let result = try await compiler.compileConcurrently(sources: files)
    #expect(try result.bytes == compiler.compile(sources: files).bytes)
}

@Test func deterministicDiagnostics() async throws {
    for source in ["func", "func f() -> Int { missing }"] {
        let files = [SourceFile(name: "first", source: source),
                     SourceFile(name: "second", source: source.replacing("f()", with: "g()"))]
        do {
            _ = try await Compiler().compileConcurrently(sources: files)
            Issue.record("missing diagnostic")
        } catch let d as CompilerDiagnostic {
            #expect(d.file == "first")
        }
    }
}
