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
