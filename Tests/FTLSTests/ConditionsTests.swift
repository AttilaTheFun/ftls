import FTLS
import Testing

private let input = """
    /* #if true
       #endif */
    #if os(macOS)
    func mac() -> Int { 1 }
    #elseif os(Linux) && (arch(arm64) || arch(x86_64)) // supported hosts
        #if FLAG && !canImport(NoSuchModule)
        func enabled() -> Int { 2 }
        #elseif canImport(Testing)
        func testing() -> Int { 3 }
        #else
        struct NotInSubset: Never {}
        #endif
    #else
    func other() -> Int { 4 }
    #endif
    """

@Test func conditionalSelection() throws {
    for (os, flags, expected) in [("macOS", ["FLAG"], "mac"), ("Linux", [], "testing"),
                                  ("Linux", ["FLAG"], "enabled"), ("WASI", [], "other")] {
        let parser = ConditionalParser(os: os, architecture: "arm64", modules: ["Testing"], defines: Set(flags))
        let tree = try parser.parse(SourceFile(name: "Input", source: input))
        #expect(tree.functions.map(\.name) == [expected])
        _ = try Compiler(parser: parser).compile(input)
    }
}

@Test func conditionLocations() throws {
    let parser = ConditionalParser(os: "Linux", architecture: "arm64")
    let source = "#if false\r\n// λλ\r\n#else\r\nfunc fails() -> Bool { missing }\r\n#endif"
    do {
        _ = try Compiler(parser: parser).compile(source)
        Issue.record("expected an error")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.line == 4)
        #expect(issue.column == 24)
        #expect(issue.offset == source.utf8.count - "missing }\r\n#endif".utf8.count)
    }
}

@Test(arguments: ["#endif", "#else", "#if true", "#if ()\n#endif", "#if a\n#else\n#else\n#endif",
                  "#if false\n#else\n#elseif true\n#endif", "#if os(Linux) junk\n#endif",
                  "#if unsupported(x)\n#endif", "#if true ||\n#endif"])
func invalidConditions(_ source: String) {
    let parser = ConditionalParser(os: "Linux", architecture: "arm64")
    #expect(throws: CompilerDiagnostic.self) {
        try parser.parse(SourceFile(name: "Input", source: source))
    }
}

@Test func stringsInsideConditionalScan() throws {
    let source = ###"""
        #if false
        func discarded() -> String { "\(")") // /* #endif" }
        let another = #"not " \#("inner \(")")") #if /*"#
        #else
        func kept(_ name: String?) -> String {
            """
            \(name ?? "the agent")…
            // ftls: ignored
            #endif
            /* #if false
            \("nested \((")"))")” // /*
            """
        }
        func raw(_ x: String) -> String { #"“\#(x)” // /* #if \n"# }
        #endif
        func last() -> Int { 42 }
        """###
    let parser = ConditionalParser(os: "Linux", architecture: "arm64")
    let tree = try parser.parse(SourceFile(name: "Input", source: source))
    #expect(tree.functions.map(\.name) == ["kept", "raw", "last"])
    #expect(tree.directives.isEmpty)
    #expect(tree.functions.last?.offset == source.utf8.count - "last() -> Int { 42 }".utf8.count)
}

@Test func multilineIndentationAndEscapes() throws {
    let source = ###"""
        func text() -> String {
            """
            a
              b\
            c "d"

            """
        }
        """###
    for newline in ["\n", "\r", "\r\n"] {
        let input = source.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: newline)
        let tree = try NativeParser().parse(SourceFile(name: "input", source: input))
        let body = try #require(tree.functions.first?.body)
        let string = try #require(tree.children(body).first)
        #expect(tree.text(string) == #""a\n  bc \"d\"\n""#)
    }
}

@Test func malformedDelimitedStrings() {
    let parser = ConditionalParser(os: "Linux", architecture: "arm64")
    for literal in ["\"\"\"x\n\"\"\"", "\"\"\"\nx\"\"\"", "\"\"\"\n x\n  \"\"\"",
                    "\"\"\"\n\tx\n  \"\"\"", "\"\"\"\nx\\\n\"\"\"", "\"\"\"\nabc",
                    "\"\"\"\n  alpha\n \n  beta\n  \"\"\"",
                    "#\"unclosed\"", "\"\\(\"unterminated\")", "\"\\((1)\""] {
        let input = "#if true\nfunc bad() -> String { " + literal + " }\n#endif"
        #expect(throws: CompilerDiagnostic.self) {
            try parser.parse(SourceFile(name: "bad.swift", source: input))
        }
    }
}

@Test func multilineClosingIndentEdit() throws {
    let parser = ConditionalParser(os: "Linux", architecture: "arm64")
    let compiler = Compiler(parser: parser, module: NativeModule("Lines", runtime: true))
    let target = Target.arm64(.linux)
    let prefix = "public func read() -> String {\n\"\"\"\n  line\n"
    var session = compiler.makeSession()
    func file(_ indent: String) -> SourceFile {
        SourceFile(name: "Lines.swift", source: prefix + indent + "\"\"\"\n}")
    }
    session.update(file("  "))
    let first = try session.compile(to: target).bytes
    session.update(file(" "))
    let changed = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [file(" ")], to: target)
    #expect(first != changed && changed == fresh.bytes)
    session.update(file("   "))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    session.update(file("  "))
    #expect(try session.compile(to: target).bytes == first)
}
