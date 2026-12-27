import FTLS
import Testing

private let contextual = """
    func make() -> Int { 42 }
    func make() -> Bool { true }
    func accept(_ value: Int) -> Int { value }
    func probe() -> Int { accept(make()) }
    """

@Test func compatibleUsesExpectedResult() async throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible))
    for target in [Target.wasm, .arm64(.linux), .arm64(.macOS)] {
        let files = [SourceFile(name: "Overloads", source: contextual)]
        let baseline = try compiler.compile(sources: files, to: target)
        let parallel = try await compiler.compileConcurrently(sources: files, to: target)
        #expect(baseline.bytes == parallel.bytes)
    }
    for mode in [Configuration.TypeChecking.explicit, .fast] {
        #expect(throws: CompilerDiagnostic.self) {
            try Compiler(configuration: .init(typeChecking: mode)).compile(contextual)
        }
    }
}

@Test func boundedAlternatives() throws {
    let limited = Compiler(configuration: .init(typeChecking: .compatible, inferenceLimit: 1))
    do {
        _ = try limited.compile(contextual)
        Issue.record("stopped after the first match without checking for ambiguity")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.message.contains("inference limit"))
    }
    let compiler = Compiler(configuration: .init(typeChecking: .compatible, inferenceLimit: 2))
    _ = try compiler.compile(contextual)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(contextual + "\nfunc ambiguous() -> Int { let x = make(); return 0 }")
    }
}

@Test func literalRankingAndAmbiguity() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible))
    let source = """
        func value(_ x: Double) -> Bool { false }
        func value(_ x: Int) -> Bool { true }
        func integer() -> Bool { value(42) }
        func decimal() -> Bool { value(4.5) }
        """
    _ = try compiler.compile(source)
    let tie = """
        func value(_ x: Int16) -> Bool { true }
        func value(_ x: UInt8) -> Bool { false }
        func fitsOne() -> Bool { value(300) }
        """
    _ = try compiler.compile(tie)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(tie + "\nfunc fitsBoth() -> Bool { value(100) }")
    }
}
