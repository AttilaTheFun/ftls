import FTLS
import Foundation
import Testing

private func makeLibrary(_ platform: ARM64Platform) throws -> ModuleInterface {
    var session = Compiler(module: NativeModule("Numbers")).makeSession()
    session.update(SourceFile(name: "A", source: """
        func twice(_ x: Int) -> Int { x * 2 }
        public func scale(_ x: Int, plus y: Int) -> Int { twice(x) + y }
        """))
    let artifact = try session.compile(to: .arm64(platform))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.exports.map(\.name) == ["scale"])
    let symbol = try #require(api.exports.first?.symbol)
    #expect(String(decoding: artifact.bytes, as: UTF8.self).contains(symbol))
    #expect(try api.swiftDeclarations().contains("Swift.Int"))
    let data = try JSONEncoder().encode(api)
    return try JSONDecoder().decode(ModuleInterface.self, from: data)
}

@Test func nativeModuleEdges() async throws {
    for platform in [ARM64Platform.linux, .macOS] {
        let api = try makeLibrary(platform)
        let compiler = Compiler(module: NativeModule("Client", dependencies: [api]))
        let input = SourceFile(name: "B", source: """
            import Numbers
            public func answer() -> Int { scale(20, plus: 2) }
            """)
        let result = try compiler.compile(sources: [input], to: .arm64(platform))
        let expected = try await compiler.compileConcurrently(sources: [input], to: .arm64(platform))
        #expect(result.bytes == expected.bytes)
        #expect(String(decoding: result.bytes, as: UTF8.self).contains(api.exports[0].symbol))
        for invalid in ["scale(1, 2)", "twice(0)", "scale(1, plus: true)"] {
            #expect(throws: CompilerDiagnostic.self) {
                try compiler.compile("import Numbers\nfunc f() -> Int { \(invalid) }", to: .arm64(platform))
            }
        }
        let other = SourceFile(name: "C", source: "func f() -> Int { scale(1, plus: 1) }")
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(sources: [input, other], to: .arm64(platform))
        }
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(sources: [input], to: .arm64(platform == .linux ? .macOS : .linux))
        }
    }
}

@Test func interfaceInvalidation() throws {
    let compiler = Compiler(module: NativeModule("Views"))
    var session = compiler.makeSession()
    let file = SourceFile(name: "File", source: "public func value() -> Int { 3 }")
    session.update(file)
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let baseline = try #require(snapshot)
    _ = try session.compile(to: .arm64(.linux))
    #expect(baseline == session.moduleInterface)
    session.update(SourceFile(name: "File", source: "func value() -> Int { 3 }"))
    #expect(session.moduleInterface == nil)
    _ = try session.compile(to: .arm64(.linux))
    #expect(session.moduleInterface?.exports.isEmpty == true)
    session.update(SourceFile(name: "File", source: "public func bad() -> Int { unknown }"))
    do {
        _ = try session.compile(to: .arm64(.linux))
        Issue.record("accepted an unresolved name")
    } catch is CompilerDiagnostic {}
    #expect(session.moduleInterface == nil)
    session.update(file)
    _ = try session.compile(to: .arm64(.linux))
    #expect(baseline == session.moduleInterface)
}

@Test(arguments: [
    "public struct A { let x: Int }",
    "struct A { let x: Int }\npublic func f(_ a: A) -> Int { a.x }",
    "public func f(_ x: Int = 1) -> Int { x }",
    "public func f(_ n: Int) -> Int { n }\npublic func f(_ n: Float) -> Float { n }",
    "public func f(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int, _ i: Int) -> Int { i }",
])
func rejectsInvalidExports(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(module: NativeModule("Client")).compile(source, to: .arm64(.linux))
    }
}

@Test func malformedInterface() {
    for bad in ["a\nb", "a\"x", "a\u{0}b", ""] {
        let api = ModuleInterface(name: "M", platform: .linux, exports: [
            .init(name: "f", labels: [], parameters: [], result: "Int", symbol: bad),
        ])
        #expect(throws: CompilerDiagnostic.self) { try api.swiftDeclarations() }
    }
}

@Test func nativeOptionalResults() throws {
    for name in ["UInt8", "UInt16", "UInt32", "UInt64", "Int", "Float", "Bool"] {
        let source = "public func choose(_ x: \(name)) -> \(name)? { x }"
        let compiler = Compiler(module: NativeModule("Options"))
        if ["UInt8", "UInt16", "UInt32"].contains(name) {
            _ = try compiler.compile(source, to: .arm64(.linux))
        } else {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
        }
    }
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler().compile("func f(_ x: Int) -> Int { switch x { case 0: return 1 default: 2 } }")
    }
}

@Test func qualifiedModuleCalls() throws {
    for platform in [ARM64Platform.linux, .macOS] {
        let target = Target.arm64(platform)
        let numbers = try makeLibrary(platform)
        let other = ModuleInterface(name: "Other", platform: platform, exports: [
            .init(name: "scale", labels: ["_", "plus"], parameters: ["Int", "Int"], result: "Int", symbol: "other_scale"),
        ])
        let module = NativeModule("Client", dependencies: [numbers, other])
        for mode in [Configuration.TypeChecking.explicit, .fast, .compatible] {
            let compiler = Compiler(configuration: .init(typeChecking: mode), module: module)
            let imports = "import Numbers\nimport Other\n"
            let source = imports + """
                public func f() -> Int { Numbers.scale(2, plus: Other.scale(3, plus: 4)) }
                """
            _ = try compiler.compile(source, to: target)
            for call in ["scale(2, plus: 3)", "Other.scale(1, 2)", "Numbers.twice(1)", "Bad.scale(1, plus: 2)"] {
                #expect(throws: CompilerDiagnostic.self) {
                    try compiler.compile(imports + "func f() -> Int { \(call) }", to: target)
                }
            }
            #expect(throws: CompilerDiagnostic.self) {
                try compiler.compile(imports + "func f(_ Numbers: Int) -> Int { Numbers.scale(1, plus: 2) }", to: target)
            }
            #expect(throws: CompilerDiagnostic.self) {
                try compiler.compile(sources: [
                    .init(name: "First", source: source),
                    .init(name: "Second", source: "func g() -> Int { Numbers.scale(2, plus: 3) }"),
                ], to: target)
            }
        }
    }
}

@Test func unsupportedRecordMethodNamesItsSignature() throws {
    let source = """
        public struct Filter: Equatable, Sendable {
            public var title: String
            public var names: [String]?
            public var note: String?
            public init(title: String) { self.title = title }
            public func hides(name: String) -> Bool { (names ?? []).contains(name) }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Filters", runtime: true))
    do {
        _ = try compiler.compile(source, to: .arm64(.linux))
        Issue.record("expected an unsupported method diagnostic")
    } catch let error as CompilerDiagnostic {
        #expect(error.message == "unsupported Swift ABI for record method 'Filter.hides(name: String) -> Bool'")
    }
}

@Test func stringDefaultGeneratorsFollowParameterOrder() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Passes", runtime: true))
    var session = compiler.makeSession()
    let source = """
        public struct Ticket: Sendable, Equatable {
            public var note: String
            public var label: String
            public var owner: String
            public init(label: String, owner: String = "guest", note: String = "") {
                self.label = label
                self.owner = owner
                self.note = note
            }
        }
        """
    let prefix = "$s6Passes6TicketV5label5owner4noteACSS_S2StcfcfA"
    session.update(SourceFile(name: "Ticket.swift", source: source))
    let object = try session.compile(to: .arm64(.linux)).bytes
    #expect(!object.contains(Array((prefix + "_\0").utf8)))
    #expect(object.contains(Array((prefix + "0_\0").utf8)))
    #expect(object.contains(Array((prefix + "1_\0").utf8)))

    let edited = source.replacingOccurrences(of: #" = "guest""#, with: "")
    session.update(SourceFile(name: "Ticket.swift", source: edited))
    let next = try session.compile(to: .arm64(.linux)).bytes
    #expect(!next.contains(Array((prefix + "0_\0").utf8)))
    #expect(next.contains(Array((prefix + "1_\0").utf8)))
}

@Test func standardModuleAndUnsignedStorage() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Values", runtime: true))
    let text = """
        import Synchronization
        public struct ProgressValue: Sendable, Equatable {
            public var path: String
            public var bytes: UInt64
            public init(path: String, bytes: UInt64) {
                self.path = path
                self.bytes = bytes
            }
        }
        """
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Values.swift", source: text))
    _ = try session.compile(to: .arm64(.linux))
    let module = session.moduleInterface
    let api = try #require(module)
    let encoded = try JSONEncoder().encode(api)
    let recovered = try JSONDecoder().decode(ModuleInterface.self, from: encoded)
    #expect(try recovered.swiftDeclarations().contains("Swift.UInt64"))
    var metadata = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(metadata["version"] as? Int == 71)
    func checkInvalid(_ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        let module = try JSONDecoder().decode(ModuleInterface.self, from: data)
        #expect(throws: CompilerDiagnostic.self) { try module.swiftDeclarations() }
    }
    var obsolete = metadata
    obsolete["version"] = 70
    try checkInvalid(obsolete)
    var records = try #require(metadata["wordRecords"] as? [[String: Any]])
    for mask in [0, 1, 3, 4] {
        records[0]["unsigned64Mask"] = mask
        metadata["wordRecords"] = records
        try checkInvalid(metadata)
    }
    for invalid in [
        text.replacingOccurrences(of: "Synchronization", with: "Unknown"),
        text.replacingOccurrences(of: "Sendable", with: "Codable, Sendable"),
        "import Synchronization\npublic func bad() -> Int { Mutex(2) }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func multiPayloadStringCases() throws {
    let compiler = Compiler(module: NativeModule("Paths", runtime: true))
    func file(_ body: String) -> SourceFile {
        SourceFile(name: "Route.swift", source: "enum Route: Hashable { case \(body) }")
    }
    let source = file("list(String), details(left: String, right: String)")
    var session = compiler.makeSession()
    session.update(source)
    let image = try session.compile(to: .arm64(.linux))
    #expect(try session.moduleInterface?.swiftDeclarations().contains("Route") == false)
    let symbols = String(decoding: image.bytes, as: UTF8.self)
    for suffix in ["SHAAMc", "SQAAMc", "Ma", "Mn", "N", "9hashValueSivg"] {
        #expect(symbols.contains("$s5Paths5RouteO" + suffix))
    }
    #expect(symbols.contains("SS4left_SS5rightt"))
    let changed = file("list(String), details(left: String, id: String)")
    session.update(changed)
    let updated = try session.compile(to: .arm64(.linux))
    #expect(image.bytes != updated.bytes)
    #expect(try compiler.compile(sources: [changed], to: .arm64(.linux)).bytes == updated.bytes)
    session.update(file("list(String), details(left: String, id: Int)"))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    session.update(source)
    #expect(try session.compile(to: .arm64(.linux)).bytes == image.bytes)
    let group = (0..<31).map { "tag\($0)(String)" }.joined(separator: ", ")
    _ = try compiler.compile(sources: [file(group + ", pair(String, String)")], to: .arm64(.linux))
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(sources: [file(group + ", pair(String, String), extra(String)")], to: .arm64(.linux))
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(sources: [source], to: .arm64(.macOS)) }
}

@Test func unsupportedStringCases() throws {
    let valid = "enum Path: Hashable { case item(String), child(left: String, right: String) }"
    let compiler = Compiler(module: NativeModule("Paths", runtime: true))
    for source in [
        "public " + valid, "private " + valid, "indirect " + valid, "@MainActor " + valid,
        valid + "\nextension Path { var raw: Int { 0 } }",
        valid + "\nprotocol String {}", valid + "\nprotocol Hashable {}",
        valid + "\npublic func id(_ x: Path) -> Path { x }",
        valid + "\nfunc test() -> Bool { Path.item(\"a\") == Path.item(\"a\") }",
        valid + "\npublic struct Item { public var path: Path? }",
        valid.replacingOccurrences(of: "Hashable", with: "Hashable, Sendable"),
        valid.replacingOccurrences(of: "right:", with: "left:"),
        valid.replacingOccurrences(of: "right: String", with: "right: String?"),
        valid.replacingOccurrences(of: "right: String", with: "right: Int"),
        valid.replacingOccurrences(of: "right: String", with: "right: String, x: String"),
        valid.replacingOccurrences(of: "item(String)", with: "item"),
        "enum Path: Hashable { case pair(String, String) }",
        "enum Path: Equatable { case list(String), child(String, String) }",
    ] {
        #expect(throws: CompilerDiagnostic.self, Comment(rawValue: source)) {
            try compiler.compile(source, to: .arm64(.linux))
        }
    }
}

@Test func internalPairEnum() throws {
    let compiler = Compiler(module: NativeModule("Pairs", runtime: true))
    var session = compiler.makeSession()
    func choice(_ cases: String) -> SourceFile {
        SourceFile(name: "Choice.swift", source: "enum Choice: Hashable { case \(cases) }")
    }
    let row = SourceFile(name: "Fields.swift", source: """
        public struct Fields: Hashable { public var name: String; public var value: String }
        """)
    let original = choice("empty, some(Fields)")
    session.update(original)
    session.update(row)
    let first = try session.compile(to: .arm64(.linux)).bytes
    let symbols = String(decoding: first, as: UTF8.self)
    for suffix in ["SHAAMc", "SQAAMc", "Ma", "Mn", "N", "4hash4intoys6HasherVz_tF"] {
        #expect(symbols.contains("$s5Pairs6ChoiceO" + suffix))
    }
    #expect(try session.moduleInterface?.swiftDeclarations().contains("Choice") == false)
    let reversed = choice("some(Fields), empty")
    session.update(reversed)
    let second = try session.compile(to: .arm64(.linux)).bytes
    #expect(second != first)
    #expect(try compiler.compile(sources: [reversed, row], to: .arm64(.linux)).bytes == second)
    session.update(choice("some(label: Fields), empty"))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    session.update(original)
    #expect(try session.compile(to: .arm64(.linux)).bytes == first)
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(sources: [original, row], to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(module: NativeModule("Pairs")).compile(sources: [original, row], to: .arm64(.linux))
    }
}

@Test func refusedPairEnums() throws {
    let compiler = Compiler(module: NativeModule("Pairs", runtime: true))
    let fields = "public struct Fields: Hashable { public var name: String; public var value: String }\n"
    let valid = "enum Choice: Hashable { case empty, some(Fields) }"
    for source in [
        "public " + valid, "private " + valid, "fileprivate " + valid, "indirect " + valid,
        "@MainActor " + valid,
        "enum Choice: Hashable { case one, two, some(Fields) }",
        "enum Choice: Hashable { case one(Fields), two(Fields) }",
        "enum Choice: Hashable { case empty, some(value: Fields) }",
        "enum Choice: Hashable { case empty, some(Fields, Fields) }",
        "enum Choice: Hashable { case empty, some(Fields?) }",
        "enum Choice: Hashable, Sendable { case empty, some(Fields) }",
        "enum Choice: Hashable { case empty, some(Fields); func ok() -> Bool { true } }",
        valid + "\nextension Choice { static func ok() -> Bool { false } }",
        valid + "\ntypealias Hashable = Int",
        valid + "\nprotocol Hashable {}",
        valid + "\npublic func leak(_ x: Choice) -> Choice { x }",
    ] {
        #expect(throws: CompilerDiagnostic.self, Comment(rawValue: source)) {
            try compiler.compile(fields + source, to: .arm64(.linux))
        }
    }
    for fieldType in [fields.replacingOccurrences(of: "Hashable", with: "Equatable"),
                      fields.replacingOccurrences(of: "value: String", with: "value: Int")] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(fieldType + valid, to: .arm64(.linux)) }
    }
}

@Test func internalNamespaceConstants() throws {
    let compiler = Compiler(module: NativeModule("LayoutKit", runtime: true))
    let source = """
        import Foundation
        enum Dimensions {
            static let glyph: CGFloat = 16
            static let gap: CGFloat = 8
            static let inset: CGFloat = 12.375
            static let wide: Double = 430.5
        }
        enum Spacing { static let value: Double = 17 }
        """
    var session = compiler.makeSession()
    func file(_ text: String) -> SourceFile { SourceFile(name: "Dimensions.swift", source: text) }
    session.update(file(source))
    let original = try session.compile(to: .arm64(.linux)).bytes
    let description = try session.moduleInterface?.swiftDeclarations()
    #expect(description?.contains("Dimensions") == false)
    let names = String(decoding: original, as: UTF8.self)
    for suffix in ["au", "gZ", "pZ", "pZMV"] {
        #expect(names.contains("$s9LayoutKit10DimensionsO5glyph10Foundation7CGFloatVv" + suffix))
        #expect(names.contains("$s9LayoutKit7SpacingO5valueSdv" + suffix))
    }
    let changed = source.replacingOccurrences(of: "12.375", with: "10.625")
    session.update(file(changed))
    let replacement = try session.compile(to: .arm64(.linux)).bytes
    #expect(original != replacement)
    #expect(try compiler.compile(sources: [file(changed)], to: .arm64(.linux)).bytes == replacement)
    session.update(file(source))
    #expect(try session.compile(to: .arm64(.linux)).bytes == original)
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
}

@Test func refusedNamespaceConstants() throws {
    let compiler = Compiler(module: NativeModule("Controls", runtime: true))
    for source in [
        "enum A { static let n: CGFloat = 1 }",
        "enum A { static let n: Double = 2; static let n: Double = 3 }",
        "enum A { static let n: Double = 9007199254740992 }",
        "enum A { static let n: Double = 2 + 1 }",
        "enum A { static let n: Double = value() }\nfunc value() -> Double { 1 }",
        "enum A { private static let n: Double = 2 }",
        "enum A { static var n: Double { 2 } }",
        "import Foundation\ntypealias CGFloat = Double\nenum A { static let n: CGFloat = 2 }",
        "enum A { static let n: Double = 2 }\nextension A { static func m() -> Int { 1 } }",
    ] {
        #expect(throws: CompilerDiagnostic.self, Comment(rawValue: source)) {
            try compiler.compile(source, to: .arm64(.linux))
        }
    }
}

@Test func synthesizedInitializerRemainsInternal() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Choice.swift", source: """
        public struct Choice: Hashable {
            public var server: String
            public var session: String
        }
        """))
    _ = try session.compile(to: .arm64(.linux))
    let module = session.moduleInterface
    let api = try #require(module)
    #expect(api.version == 72)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public struct `Choice`"))
    #expect(!declarations.contains("public init("))
}
