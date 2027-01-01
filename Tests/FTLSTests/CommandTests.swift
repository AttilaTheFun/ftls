import FTLS
import Testing

private typealias CommandSession = WasmPackageSession
private let outputPath = "Sources/Tool/main.swift"

private func command(_ source: String, path: String = outputPath, extras: [SourceFile] = []) throws -> CommandSession {
    try CommandSession(product: .init(package: "board", name: "Report", target: "Tool", kind: .command),
                       targets: [.init("Tool", sources: [.init(name: path, source: source)] + extras)])
}

@Test func commandOutputLimits() throws {
    for text in ["print(0)", "print(\"\")", "print(\"" + String(repeating: "x", count: 65_503) + "\")",
                 String(repeating: "print(-1)\n", count: 128)] {
        var session = try command(text)
        let object = try session.compile()
        #expect(object.modules.last?.exports == ["memory", "_start"])
        #expect(object.bytes.starts(with: [0,97,115,109]))
    }
    for text in ["print(\"" + String(repeating: "x", count: 65_504) + "\")",
                 "print(1)\nprint(\"" + String(repeating: "x", count: 65_492) + "\")",
                 String(repeating: "print(-1)\n", count: 129)] {
        #expect(throws: CompilerDiagnostic.self) {
            var session = try command(text)
            _ = try session.compile()
        }
    }
}

@Test func commandWithNoOutput() throws {
    for text in ["", "// no output", "public func only() -> Int { 0 }"] {
        var session = try command(text)
        let built = try session.compile()
        #expect(built.modules.last?.exports == ["memory", "_start"])
        #expect(built.modules.last?.metrics.filesParsed == 1)
        #expect(try session.compile().bytes == built.bytes)
    }
    for (name, source) in [
        ("Sources/Tool/Other.swift", "public func only() -> Int { 0 }"),
        (outputPath, "func unused() -> Int { missing() }"),
    ] {
        #expect(throws: CompilerDiagnostic.self) {
            var session = try command(source, path: name)
            _ = try session.compile()
        }
    }
    #expect(throws: CompilerDiagnostic.self) {
        var session = try command("", extras: [.init(name: "Sources/Tool/nested/main.swift", source: "")])
        _ = try session.compile()
    }
}

@Test func commandOutputBoundaryEdit() throws {
    func source(_ count: Int) -> String { "print(\"" + String(repeating: "x", count: count) + "\")" }
    var session = try command(source(65_503))
    let exact = try session.compile()
    try session.update(.init(name: outputPath, source: source(65_504)), in: "Tool")
    do {
        _ = try session.compile()
        Issue.record("accepted 65505 output bytes")
    } catch let error as CompilerDiagnostic {
        #expect(error.file == outputPath && error.message.contains("65504"))
    }
    #expect(session.lastSuccessfulBuild?.bytes == exact.bytes)
    try session.update(.init(name: outputPath, source: ""), in: "Tool")
    let quiet = try session.compile()
    var fresh = try command("")
    #expect(try fresh.compile().bytes == quiet.bytes)
    try session.update(.init(name: outputPath, source: source(65_503)), in: "Tool")
    #expect(try session.compile().bytes == exact.bytes)
}

@Test func commandEntryRefusals() throws {
    for text in [
        "import Foundation\nprint(1)",
        "print()", "print(1, 2)", "print(x: 1)", "print(2, terminator: \"\")",
        "print(true)", "print(readLine())", "print(CommandLine.arguments.count)",
        "print(1)\nlet x = 3", "print(1) print(2)", "print(1)\n@main struct App {}",
        "func print(_ n: Int) -> Int { n }\nprint(1)", "print(unknown(1))",
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(text)") {
            var value = try command(text)
            _ = try value.compile()
        }
    }
    #expect(throws: CompilerDiagnostic.self) {
        var value = try command("print(1)", path: "Sources/Tool/Main.swift")
        _ = try value.compile()
    }
    #expect(throws: CompilerDiagnostic.self) {
        var value = try command("print(1)", extras: [
            .init(name: "Sources/Tool/Other.swift", source: "func print(_ n: Int) -> Int { n }"),
        ])
        _ = try value.compile()
    }
    #expect(throws: CompilerDiagnostic.self) { _ = try NativeParser().parse(.init(name: "main.swift", source: "print(1)")) }
    #expect(throws: CompilerDiagnostic.self) {
        var library = try CommandSession(product: .init(package: "p", name: "Tool", target: "Tool"),
                                         targets: [.init("Tool", sources: [.init(name: outputPath, source: "print(1)")])])
        _ = try library.compile()
    }
}

@Test func commandEditsAndRefusal() throws {
    let initial = "print(1)\nprint(\"ok\")"
    var value = try command(initial)
    let a = try value.compile()
    try value.update(.init(name: outputPath, source: "print(2)\nprint(\"edit\")"), in: "Tool")
    let b = try value.compile()
    #expect(b.bytes != a.bytes)
    try value.update(.init(name: outputPath, source: "print(2)\nreadLine()"), in: "Tool")
    do {
        _ = try value.compile()
        Issue.record("accepted input")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.file == outputPath && issue.line == 2)
    }
    #expect(value.lastSuccessfulBuild?.bytes == b.bytes)
    try value.update(.init(name: outputPath, source: initial), in: "Tool")
    #expect(try value.compile().bytes == a.bytes)
}
