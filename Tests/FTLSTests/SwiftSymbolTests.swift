import FTLS
import Testing

@Test func swiftFreeFunctionSymbols() {
    func symbol(_ name: String, _ params: [String], _ result: String, labels: [String]? = nil) -> String? {
        SwiftSymbol.function(module: "Demo", name: name, labels: labels ?? Array(repeating: "_", count: params.count),
                             parameters: params, result: result)
    }
    #expect(symbol("answer", [], "Int") == "$s4Demo6answerSiyF")
    #expect(symbol("one", ["Int"], "Int") == "$s4Demo3oneyS2iF")
    #expect(symbol("one", ["Int"], "Int", labels: ["n"]) == "$s4Demo3one1nS2i_tF")
    #expect(symbol("ignore", ["Int"], "Void") == "$s4Demo6ignoreyySiF")
    #expect(symbol("add", ["Int", "Int"], "Int") == "$s4Demo3addyS2i_SitF")
    #expect(symbol("add", ["Int", "Int"], "Int", labels: ["_", "plus"]) == "$s4Demo3add_4plusS2i_SitF")
    #expect(symbol("isReady", ["Bool"], "Bool") == "$s4Demo7isReadyyS2bF")
    #expect(symbol("runDemo", ["Float"], "Double") == "$s4Demo03runA0ySdSfF")
    #expect(symbol("add", ["UInt8"], "Int") == "$s4Demo3addySis5UInt8VF")
    #expect(symbol("multiply", ["UInt8", "UInt8"], "UInt8") == "$s4Demo8multiplyys5UInt8VAD_ADtF")
    #expect(symbol("hexDigit", ["Unicode.Scalar"], "UInt32?") == "$s4Demo8hexDigitys6UInt32VSgs7UnicodeO6ScalarVF")
    #expect(symbol("divisor", ["Int"], "[UInt8]", labels: ["degree"]) == "$s4Demo7divisor6degreeSays5UInt8VGSi_tF")
    #expect(symbol("remainder", ["[UInt8]", "Int"], "[UInt8]", labels: ["_", "degree"]) ==
            "$s4Demo9remainder_6degreeSays5UInt8VGAF_SitF")
    #expect(symbol("copy", ["[Int]", "[Int]", "[Int]"], "[Int]") == "$s4Demo4copyySaySiGAC_A2CtF")
    #expect(symbol("readBytes", ["[UInt8]", "UInt8", "UInt8", "[UInt8]"], "[UInt8]") ==
            "$s4Demo9readBytesySays5UInt8VGAE_A2dEtF")
    #expect(symbol("name", ["String", "String"], "Bool") == "$s4Demo4nameySbSS_SStF")
    #expect(symbol("other", ["Character"], "Int") == nil)
    #expect(symbol("1x", ["Int"], "Bool") == nil)
    #expect(symbol("duplicate", ["Int"], "Int", labels: ["duplicate"]) == nil)
}

@Test func readStockInterface() throws {
    let header = """
        // swift-interface-format-version: 1.0
        // swift-compiler-version: Swift version 6
        // swift-module-flags: -target aarch64-unknown-linux-gnu -module-name Demo
        import Swift

        """
    func parse(_ s: String) throws -> ModuleInterface {
        try ModuleInterface(swiftInterface: .init(name: "Demo.swiftinterface", source: header + s), platform: .linux)
    }
    let result = try parse("public func add(_ a: Swift.Int, _ b: Swift.Int) -> Swift.Int")
    _ = try parse("public enum Math { public static func K() -> Swift.Int }")
    do {
        _ = try parse("public enum Math { public static func \u{212A}() -> Swift.Int }")
        Issue.record("accepted a non-NFC member in a Swift interface")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("U+212A"))
        #expect(error.message.contains("Use NFC 'K'"))
    }
    #expect(result.exports.first?.symbol == "$s4Demo3addyS2i_SitF")
    #expect(try parse(result.swiftDeclarations()) == result)
    #expect(try parse("public func add(_ a: Swift::Int, _ b: Swift::Int) -> Swift::Int") == result)
    for invalid in ["public struct A {}", "public func bad(_ x: Swift.Character)",
                    "public func bad() async", "public func bad() throws", "public func bad() {}",
                    "public func bad(_ n: Int = 0)", "@_silgen_name(\"bad$\") public func bad(_ c: Swift.Character)"] {
        #expect(throws: CompilerDiagnostic.self) { try parse(invalid) }
    }
    #expect(throws: CompilerDiagnostic.self) {
        try ModuleInterface(swiftInterface: .init(name: "Demo.swiftinterface", source: header), platform: .macOS)
    }
}

@Test func enumNamespaceABI() throws {
    let source = """
        public enum VersionTitle {
            public static func of(version: String, build: String?) -> String { build ?? version }
            public static func size(_ value: Int) -> Int { twice(value) }
            static func twice(_ x: Int) -> Int { x + x }
        }
        public enum Another {
            public static func size(_ value: Int) -> Int { value + 1 }
        }
        """
    let compiler = Compiler(module: NativeModule("VisorProtocol", runtime: true))
    var session = compiler.makeSession()
    let target = Target.arm64(.linux)
    session.update(SourceFile(name: "Title.swift", source: source))
    _ = try session.compile(to: target)
    let interface = session.moduleInterface
    let api = try #require(interface)
    #expect(api.version == 2)
    #expect(api.exports.map(\.enumOwner) == ["VersionTitle", "VersionTitle", "Another"])
    #expect(api.exports.first?.symbol == "$s13VisorProtocol12VersionTitleO2of7version5buildS2S_SSSgtFZ")
    let header = """
        // swift-interface-format-version: 1.0
        // swift-compiler-version: FTLS
        // swift-module-flags: -target aarch64-unknown-linux-gnu -module-name VisorProtocol
        import Swift

        """
    let file = SourceFile(name: "VisorProtocol.swiftinterface", source: header + (try api.swiftDeclarations()))
    #expect(try ModuleInterface(swiftInterface: file, platform: .linux) == api)
    let consumer = Compiler(module: NativeModule("Client", dependencies: [api], runtime: true))
    let call = "import VisorProtocol\npublic func use(_ n: Int) -> Int { VersionTitle.size(n) + VisorProtocol.Another.size(n) }"
    _ = try consumer.compile(call, to: target)
    for invalid in [
        "import VisorProtocol\nfunc f() -> Int { size(1) }",
        "import VisorProtocol\nfunc f() -> Int { VersionTitle.twice(1) }",
        "import VisorProtocol\nfunc f(_ VersionTitle: Int) -> Int { VersionTitle.size(1) }",
        "func f() -> Int { VersionTitle.size(1) }",
        "public enum E { case value; public static func g() -> Int { 1 } }",
        "public enum E { public static func g() -> Int { 1 } }\npublic struct S { let n: Int }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try consumer.compile(invalid, to: target) }
    }
}

@Test func rejectUnimplementedSynthesis() throws {
    for source in [
        "struct S: Hashable { let n: Int }",
        "struct S: Codable, Sendable { let n: Int }",
        "enum Choice: String, Codable { case a, b }",
        "struct S { let n: Int; init(_ n: Int) throws { self.n = n } }",
    ] {
        let file = SourceFile(name: "Shape.swift", source: source)
        _ = try NativeParser().parse(file)
        #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source) }
    }
    for literal in ["[1, 2: 3]", "[1: 2, 3]", "[1:]", "[: 1]"] {
        let file = SourceFile(name: "Bad.swift", source: "func f() { let x = \(literal) }")
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(file) }
    }
}

@Test func invalidStoredDefaults() {
    for source in [
        "struct S { let x: Int = 1; init() { self.x = 2 } }",
        "struct S { var x: Int = false; init() {} }",
        "struct S { var x: Int = y; init(_ y: Int) {} }",
        "struct S { var x: Int = false }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source) }
    }
}

@Test func synthesizedDefaultInitializer() throws {
    _ = try Compiler().compile("struct S { var x: Int = 1 }")
    _ = try Compiler().compile("struct S { var x: Int = 1 }\nfunc get() -> Int { S().x }")
}

@Test func storedDefaultEditInvalidatesInitializer() throws {
    let compiler = Compiler()
    var session = compiler.makeSession()
    func source(_ revision: Int) -> SourceFile {
        SourceFile(name: "State.swift", source: """
            struct State {
                var revision: Int32 = \(revision)
                init() { revision += 1 }
            }
            func value() -> Int32 { State().revision }
            """)
    }
    session.update(source(1))
    let first = try session.compile()
    session.update(source(2))
    let second = try session.compile()
    #expect(first.bytes != second.bytes)
    #expect(try compiler.compile(sources: [source(2)]).bytes == second.bytes)
}
