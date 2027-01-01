import Foundation
@_spi(Driver) import FTLS
import Testing

@Test func stringGetterVisibilityAcrossEdits() throws {
    let compiler = Compiler(module: NativeModule("TextKit", runtime: true))
    var session = compiler.makeSession()
    let client = SourceFile(name: "Use.swift", source: "public func read(_ s: String) -> String { s.folded }")
    let shared = "extension String { var folded: String { self.lowercased() } }"
    session.update(client)
    session.update(SourceFile(name: "Text.swift", source: shared))
    let baseline = try session.compile(to: .arm64(.linux)).bytes
    for access in ["private", "fileprivate"] {
        let member = shared.replacingOccurrences(of: "var folded", with: "\(access) var folded")
        for restricted in ["\(access) \(shared)", member] {
            let standalone = restricted + "\npublic func identity(_ s: String) -> String { s }"
            let localObject = try compiler.compile(standalone, to: .arm64(.linux))
            #expect(!String(decoding: localObject, as: UTF8.self).contains("$sSS7TextKitE6foldedSSvg"))
            // Changing only visibility must invalidate the other file's call.
            session.update(SourceFile(name: "Text.swift", source: restricted))
            #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
            session.update(SourceFile(name: "Text.swift", source: shared))
            let recovered = try session.compile(to: .arm64(.linux)).bytes
            #expect(recovered == baseline)
        }
    }
}

@Test func internalPayloadProjections() throws {
    let model = """
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        public struct Message: Equatable {
            public let title: String
            public let body: String
            public let author: String
            public init(title: String, body: String, author: String) {
                self.title = title
                self.body = body
                self.author = author
            }
        }
        """
    let extensionSource = """
        extension Message {
            var packet: Packet { .text(body) }
            init?(packet: Packet) {
                guard case .text(let text) = packet else { return nil }
                self.init(title: "", body: text, author: "")
            }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Mail", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Model.swift", source: model))
    for access in ["", "fileprivate ", "private ", ""] {
        session.update(SourceFile(name: "Extension.swift", source: access + extensionSource))
        let artifact = try session.compile(to: .arm64(.linux))
        let notes = session.entryPointNotes
        #expect(notes.isEmpty)
        let object = String(decoding: artifact.bytes, as: UTF8.self)
        let snapshot = session.moduleInterface
        let api = try #require(snapshot)
        let text = try api.swiftDeclarations()
        #expect(!text.contains("`packet`"))
        #expect(!object.contains("$s4Mail7MessageV6packetAA6PacketOvpMV"))
        for symbol in ["$s4Mail7MessageV6packetAA6PacketOvg", "$s4Mail7MessageV6packetACSgAA6PacketO_tcfC"] {
            #expect(object.contains(symbol + "\0") == access.isEmpty)
            #expect(object.contains(symbol + "_ftls\0") == access.isEmpty)
        }
    }
}

@Test func internalStringProperty() throws {
    let compiler = Compiler(module: NativeModule("TextKit", runtime: true))
    var session = compiler.makeSession()
    let source = """
        extension String {
            var folded: String { self.lowercased() }
            private var hidden: String { self }
            fileprivate var other: String { self }
        }
        public func fold(_ s: String) -> String { s.folded }
        """
    session.update(SourceFile(name: "Text.swift", source: source))
    let bytes = try session.compile(to: .arm64(.linux)).bytes
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    let text = try api.swiftDeclarations()
    #expect(text.contains("func `fold`"))
    #expect(!text.contains("folded"))
    let object = String(decoding: bytes, as: UTF8.self)
    #expect(object.contains("$sSS7TextKitE6foldedSSvg"))
    #expect(!object.contains("$sSS7TextKitE6hiddenSSvg"))
    #expect(!object.contains("$sSS7TextKitE5otherSSvg"))
}

@Test func internalStringMethods() throws {
    let source = """
        import Formatting
        extension String {
            func aligned(_ width: Int) -> String {
                count >= width ? self : String(repeating: ".", count: width - count) + self
            }
            func aligned(to count: Int) -> String {
                self.count >= count ? self : self + String(repeating: ".", count: count - self.count)
            }
            func annotated(_ n: Int) -> String {
                let count = n
                let isEmpty = count == 0
                return isEmpty ? "-" : self
            }
            func caption(_ n: Int) -> String {
                isEmpty ? "empty" : self
            }
        }
        """
    let nameOnly = ModuleInterface(name: "Formatting", platform: .linux, exports: [])
    let module = NativeModule("TextKit", dependencies: [nameOnly], runtime: true)
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: module)
    var session = compiler.makeSession()
    let use = SourceFile(name: "Use.swift", source: """
        public func align(_ text: String, _ width: Int) -> String {
            text.aligned(width).aligned(to: width)
        }
        """)
    session.update(use)
    session.update(SourceFile(name: "Text.swift", source: source))
    let target = Target.arm64(.linux)
    let first = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    let text = try api.swiftDeclarations()
    #expect(text.contains("func `align`"))
    #expect(!text.contains("aligned") && !text.contains("annotated") && !text.contains("caption"))
    let symbols = String(decoding: first.bytes, as: UTF8.self)
    #expect(symbols.contains("$sSS7TextKitE7alignedySSSiF\0"))
    #expect(symbols.contains("$sSS7TextKitE7aligned2toSSSi_tF\0"))
    #expect(symbols.contains("$sSS7TextKitE9annotatedySSSiF\0"))
    #expect(symbols.contains("$sSS7TextKitE7captionySSSiF\0"))
    for (from, to) in [
        ("func aligned(_", "private func aligned(_"),
        ("func aligned(to", "fileprivate func aligned(to"),
        ("_ width: Int", "_ width: Int = 4"),
        ("to count: Int", "_ count: Int"),
        ("_ width: Int", "_ width: String"),
        ("func aligned(_", "mutating func aligned(_"),
        ("count >= width", "unavailable >= width"),
        ("count >= width", "Formatting.width >= width"),
        ("count >= width", "Formatting.measure(self) >= width"),
        ("isEmpty ? \"empty\"", "isMissing ? \"empty\""),
    ] {
        let edit = source.replacingOccurrences(of: from, with: to)
        #expect(edit != source)
        session.update(SourceFile(name: "Text.swift", source: edit))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    session.update(SourceFile(name: "Text.swift", source: source))
    let recovered = try session.compile(to: target)
    #expect(recovered.bytes == first.bytes)
    for invalid in [
        "public func outside(_ s: String) -> Int { count }",
        "public func outside(_ s: String) -> Bool { isEmpty }",
        "extension String { static func outside(_ n: Int) -> Int { count } }",
        "extension String { func padded(_ count: Int) -> String { count } }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
}

@Test func stringExtensionMemberLookup() throws {
    let source = """
        extension String {
            var count: Int { 9 }
            var isEmpty: Bool { false }
            func prefixing(_ count: Int) -> String {
                let isEmpty: Bool = count == 0
                return isEmpty || self.isEmpty ? self : String(repeating: ".", count: self.count)
            }
            func inspect(_ limit: Int) -> String {
                count == limit && !isEmpty ? self : ""
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Checks", runtime: true))
    let bytes = try compiler.compile(source, to: .arm64(.linux))
    let symbols = String(decoding: bytes, as: UTF8.self)
    #expect(symbols.contains("$sSS6ChecksE5countSivg\0"))
    #expect(symbols.contains("$sSS6ChecksE7isEmptySbvg\0"))
}

@Test func stringMethodLabelsAndOverloads() throws {
    let source = """
        extension String {
            func marked(marked n: Int) -> String { self }
            func marked(Checks n: Int) -> String { self }
            func Checks(_ n: Int) -> String { self }
            func Checks(Checks n: Int) -> String { self }
            func prefix(_ n: Int) -> String { self + "!" }
            func contains(_ n: Int) -> String { self }
        }
        public func first(_ value: String, _ n: Int) -> String { value.prefix(n) }
        public func check(_ value: String, _ n: Int) -> String { value.contains(n) }
        public func original(_ value: String, _ other: String) -> Bool { value.contains(other) }
        """
    let compiler = Compiler(module: NativeModule("Checks", runtime: true))
    let bytes = try compiler.compile(source, to: .arm64(.linux))
    let object = String(decoding: bytes, as: UTF8.self)
    for suffix in ["6markedABSSSi_tF", "6markedAASSSi_tF", "AAySSSiF", "A2ASSSi_tF"] {
        #expect(object.contains("$sSS6ChecksE" + suffix + "\0"))
    }
}

@Test func optionalTextFromMixedFields() throws {
    let source = """
        public struct PathSummary: Equatable {
            public let name: String
            public let visible: Bool
            public let groups: [String]
            public let paths: [String]
            public init(name: String, visible: Bool, groups: [String], paths: [String]) {
                self.name = name
                self.visible = visible
                self.groups = groups
                self.paths = paths
            }
            public var title: String? {
                guard visible else { return nil }
                let prefix = switch (groups.contains("a"), groups.contains("b")) {
                case (true, true): name + " both"
                case (false, true): "second"
                default: "other"
                }
                let list = paths.count > 1 ? paths.dropLast().joined(separator: ",") + "/" + paths[paths.count - 1] : paths.first
                return prefix + ":" + (list ?? "none")
            }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Paths", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Paths.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 81)
    #expect(try api.swiftDeclarations().contains("var `title`: Swift.String? { get }"))
    let data = try JSONEncoder().encode(api)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["version"] = 74
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
}

@Test func foundationSearchVisibility() throws {
    let compiler = Compiler(configuration: Configuration(typeChecking: .compatible),
                            module: NativeModule("Search", runtime: true))
    let target = Target.arm64(.linux)
    for expression in ["text.range(of: key)", "text.dropFirst().range(of: key)", "text.components(separatedBy: key)"] {
        let body = expression.contains("components") ? "return " + expression + ".isEmpty" :
            "guard let match = " + expression + " else { return false }\nreturn true"
        let source = "public func finds(_ text: String, _ key: String) -> Bool { " + body + " }"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: target) }
        _ = try compiler.compile("import Foundation\n" + source, to: target)

        var session = compiler.makeSession()
        session.update(SourceFile(name: "Search.swift", source: source))
        let sibling = SourceFile(name: "Other.swift", source: "import Foundation")
        session.update(sibling)
        let original = try session.compile(to: target)
        session.update(SourceFile(name: "Other.swift", source: ""))
        do {
            _ = try session.compile(to: target)
            Issue.record("removing the last Foundation import kept \(expression)")
        } catch is CompilerDiagnostic {}
        session.update(sibling)
        let restored = try session.compile(to: target)
        #expect(original.bytes == restored.bytes)
    }
}

@Test(arguments: [false, true])
func characterArraySlices(_ optimize: Bool) throws {
    let source = #"""
        public func traceOrderToken(_ input: String, _ tag: String) -> String? {
            let text = Array("\(input)")
            let token = Array(tag)
            guard text.count >= token.count else { return nil }
            for start in 0...(text.count - token.count) where Array(text[start..<start + token.count]) == token {
                let rest = text[(start + token.count)...].drop { $0.isNumber }
                guard rest.first == ":" else { return nil }
                let digits = text[(start + token.count)...].prefix { $0.isNumber }
                return String(digits) + "|" + String(rest.dropFirst().drop { $0 == " " })
            }
            return nil
        }
        public func traceOrderIndices(_ input: String, _ skip: Int) -> String {
            let values = Array(input)
            let tail = values.dropFirst(skip)
            let part = tail[..<tail.endIndex].drop(while: { c in c.isNumber })
            let fresh = Array(part)
            if part.isEmpty { return String(part.startIndex) }
            let first = part[part.startIndex...part.startIndex]
            guard first == part[...part.startIndex], part[part.startIndex] == fresh[0] else { return "mismatch" }
            return "\(part.startIndex):\(part.endIndex):\(fresh.startIndex):" + String(first)
        }
        """#
    for checking in [Configuration.TypeChecking.compatible, .fast] {
        let compiler = Compiler(configuration: .init(typeChecking: checking, optimize: optimize),
                                module: NativeModule("Selections", runtime: true))
        for platform in [ARM64Platform.linux, .macOS] {
            let object = try compiler.compile(source, to: .arm64(platform))
            let symbols = String(decoding: object, as: UTF8.self)
            #expect(symbols.contains("ftls1_string_characterBounds"))
            #expect(symbols.contains("ftls1_string_dropCharacters"))
        }
        for invalid in [
            source.replacingOccurrences(of: "Array(tag)", with: "Array(2)"),
            source.replacingOccurrences(of: "start..<start", with: "input.startIndex..<start"),
            source.replacingOccurrences(of: "$0.isNumber", with: "$0"),
            source.replacingOccurrences(of: "fresh[0]", with: "fresh[false]"),
            source.replacingOccurrences(of: "String(first)", with: #""\(first)""#),
        ] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
        }
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source, to: .wasm) }
}

@Test func nativeStrings() throws {
    let text = #"""
        public func starts(_ name: String) -> Bool {
            !name.isEmpty && name.hasPrefix("A") && !name.hasSuffix("β") && name.contains("-")
        }
        public func choose(_ a: String, _ b: String) -> String { a < b ? a : b }
        public func count(_ a: String) -> Int { a.count }
        public func symbol() -> String { "📱" }
        """#
    for platform in [ARM64Platform.linux, .macOS] {
        let module = NativeModule("TextTools", runtime: true)
        var session = Compiler(module: module).makeSession()
        session.update(SourceFile(name: "Text", source: text))
        _ = try session.compile(to: .arm64(platform))
        let snapshot = session.moduleInterface
        let api = try #require(snapshot)
        #expect(api.exports.map(\.result) == ["Bool", "String", "Int", "String"])
        #expect(try api.swiftDeclarations().contains("Swift.String"))
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(text) }
}

@Test(arguments: [
    #"public func f() -> String { "\q" }"#,
    #"public func f() -> String { "\u{D800}" }"#,
    #"public func f(_ x: Int) -> String { x }"#,
    #"public func f(_ x: String) -> Bool { x.hasPrefix(1) }"#,
    #"public func f(_ x: String, _ a: String, _ b: String, _ c: String, _ d: String, _ n: Int) -> String { x }"#,
    "public func f(_ x: String) -> String { x }\npublic func g(_ x: String) -> String { f(42) }",
])
func rejectUnsafeStringCases(_ text: String) {
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(module: NativeModule("TextTools", runtime: true)).compile(text, to: .arm64(.linux))
    }
}

@Test(arguments: [Configuration.TypeChecking.fast, .compatible])
func splitKeepsSubstringElements(_ mode: Configuration.TypeChecking) throws {
    let compiler = Compiler(configuration: .init(typeChecking: mode), module: NativeModule("Fields", runtime: true))
    let source = """
        public func field(_ s: String, _ skip: Bool) -> String {
            let fields = s.dropFirst().split(separator: "/", omittingEmptySubsequences: skip)
            guard let found = fields.first(where: { !$0.isEmpty }),
                  let start = found.firstIndex(of: "=") else { return "" }
            return String(s[start...])
        }
        """
    _ = try compiler.compile(source, to: .arm64(.linux))
    // A slice requires an explicit conversion to return an owned String.
    let invalid = source.replacingOccurrences(of: "String(s[start...])", with: "fields[0]")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
}

@Test(arguments: [Configuration.TypeChecking.fast, .compatible])
func isolatedTextForward(_ checking: Configuration.TypeChecking) throws {
    let source = """
        import Facade
        public enum Relay {
            @MainActor public static var current: String? {
                get { Mailbox.text }
                set { Mailbox.text = newValue }
            }
        }
        """
    let definition = """
        @MainActor public enum Mailbox {
            public static var text: String? {
                get { nil }
                set {}
            }
        }
        """
    typealias Action = StockModuleGraph.Action
    func action(_ name: String, _ files: [String], _ inputs: [String], configuration: String = "linux") -> Action {
        Action(name: name, output: "bin/" + name + ".swiftmodule", configuration: configuration,
               target: "aarch64-unknown-linux-gnu", swiftVersion: 5, sources: files, moduleInputs: inputs)
    }
    let target = Target.arm64(.linux)
    let config = Configuration(typeChecking: checking)
    func compile(_ code: String, supplier: String, exported: String = "@_exported import Backend",
                 edges: [String] = ["bin/Backend.swiftmodule"], configuration: String = "linux",
                 second: String = "public struct Other {}", omit: Bool = false, sibling: String? = nil,
                 unrelated: Bool = false) throws -> (ModuleInterface, String) {
        let file = SourceFile(name: "Relay.swift", source: code)
        var inputs = [file]
        if let sibling { inputs.append(SourceFile(name: "Sibling.swift", source: sibling)) }
        let entry = action("Kit", inputs.map(\.name), ["bin/Facade.swiftmodule"])
        let facade = action("Facade", ["Exports.swift"], edges)
        let backend = action("Backend", ["Mailbox.swift", "Other.swift"], [], configuration: configuration)
        var producers = [facade, backend]
        var dependencies = inputs + [SourceFile(name: "Exports.swift", source: exported),
                                     SourceFile(name: "Mailbox.swift", source: supplier)]
        if !omit { dependencies.append(SourceFile(name: "Other.swift", source: second)) }
        if unrelated {
            producers.append(action("Unused", ["Unused.swift"], []))
            dependencies.append(SourceFile(name: "Unused.swift", source: "public struct Unexpected {}"))
        }
        let graph = StockModuleGraph(consumer: entry, producers: producers, files: dependencies)
        let module = NativeModule("Kit", runtime: true, swiftVersion: 5, stockGraph: graph)
        var session = Compiler(configuration: config, module: module).makeSession()
        for input in inputs { session.update(input) }
        let image = try session.compile(to: target)
        let current = session.moduleInterface
        return (try #require(current), String(decoding: image.bytes, as: UTF8.self))
    }
    let (api, symbols) = try compile(source, supplier: definition)
    #expect(api.version == 143)
    let header = try api.swiftDeclarations()
    #expect(header.contains("@_Concurrency.MainActor public static var `current`: Swift.String? { get set }"))
    let stem = "$s3Kit5RelayO7currentSSSgv"
    for suffix in ["gZ", "sZ", "MZ", "pZMV"] { #expect(symbols.contains(stem + suffix + "\0")) }
    for suffix in ["gZ", "sZ"] { #expect(symbols.contains("$s7Backend7MailboxO4textSSSgv" + suffix + "\0")) }
    #expect(!symbols.contains("$s6Facade"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for bad in [json.replacingOccurrences(of: "\"version\":143", with: "\"version\":142"),
                json.replacingOccurrences(of: "\"mainActor\":true", with: "\"mainActor\":false"),
                json.replacingOccurrences(of: "SSSgvgZ", with: "SSSgvsZ")] {
        let broken = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try broken.swiftDeclarations() }
    }
    #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, omit: true) }
    #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, configuration: "macOS") }
    #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, edges: ["wrong/Backend.swiftmodule"]) }
    #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, exported: "import Backend") }
    #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, unrelated: true) }
    for other in ["extension Mailbox {}", "public typealias String = Int", "public enum MainActor {}"] {
        #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, second: other) }
    }
    for edges in [["bin/Backend.swiftmodule", "other/Backend.swiftmodule"],
                  ["bin/Backend.swiftmodule", "bin/Backend.swiftmodule"]] {
        #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, edges: edges) }
    }
    let actor = """
        @MainActor public final class User {
            public var counter = 0
            public init() {}
            public func empty() -> Bool { Relay.current == nil }
            public func write(_ value: String) { Relay.current = value }
            public func repeatValue() { Relay.current = Relay.current }
            public func reset() { Relay.current = nil }
        }
        """
    let otherFile = #"public func title(_ i: Int) -> String { "Mailbox \(i)" } // Mailbox"#
    _ = try compile(source, supplier: definition, second: otherFile, sibling: actor)
    let ordinary = actor.replacingOccurrences(of: "@MainActor ", with: "")
    for sibling in [ordinary, "public enum Mailbox {}", "public final class Mailbox { public init() {} }",
                    "public func peek() -> Bool { Relay.current == nil }",
                    "public func clear() { Relay.current = nil }"] {
        #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: definition, sibling: sibling) }
    }
    for token in ["@MainActor", "public static", "set {}", "?"] {
        let invalid = definition.replacingOccurrences(of: token, with: "")
        #expect(throws: CompilerDiagnostic.self) { try compile(source, supplier: invalid) }
    }
    for (token, replacement) in [("@MainActor", ""), ("= newValue", "= nil"), ("set { Mailbox", "set { Unknown"),
                                 ("String?", "String"), ("import Facade", ""), ("text = ", "other = ")] {
        let invalid = source.replacingOccurrences(of: token, with: replacement)
        #expect(throws: CompilerDiagnostic.self) { try compile(invalid, supplier: definition) }
    }
    let client = Compiler(configuration: config, module: NativeModule("Use", dependencies: [api], runtime: true))
    let forward = source.replacingOccurrences(of: "import Facade", with: "import Kit")
        .replacingOccurrences(of: "enum Relay", with: "enum Output")
        .replacingOccurrences(of: "Mailbox.text", with: "Kit.Relay.current")
    _ = try client.compile(forward, to: target)
    _ = try client.compile("import Kit\n" + actor, to: target)
    _ = try client.compile("import Kit\n" + actor.replacingOccurrences(of: "Relay.", with: "Kit.Relay."), to: target)
    #expect(throws: CompilerDiagnostic.self) { try client.compile("import Kit\n" + ordinary, to: target) }
    #expect(throws: CompilerDiagnostic.self) { try client.compile(actor, to: target) }
    for body in ["public func read() -> String? { Relay.current }", "public func reset() { Relay.current = nil }"] {
        #expect(throws: CompilerDiagnostic.self) { try client.compile("import Kit\n" + body, to: target) }
    }
}

@Test(arguments: [Configuration.TypeChecking.fast, .compatible])
func internalRecordMethodsAcrossFiles(_ mode: Configuration.TypeChecking) throws {
    let compiler = Compiler(configuration: .init(typeChecking: mode), module: NativeModule("Tokens", runtime: true))
    let record = """
        public struct Token: Hashable {
            public let text: String
            public init(text: String) { self.text = text }
            static func unpack(_ part: Substring) -> String { String(part.dropFirst()) }
            func search(_ alternate: String) -> String {
                let parts = text.split(separator: "/", omittingEmptySubsequences: true)
                let match = parts.first(where: { $0.hasPrefix("+") }) ?? parts.first(where: { $0.hasPrefix("-") })
                return match.map(Self.unpack) ?? alternate
            }
        }
        """
    let client = """
        public func read(_ s: String) -> String {
            let token = Token(text: s)
            return token.search("missing")
        }
        """
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Token.swift", source: record))
    session.update(SourceFile(name: "Use.swift", source: client))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("read"))
    #expect(!declarations.contains("unpack") && !declarations.contains("search"))
    for access in ["private", "fileprivate"] {
        let restricted = record.replacingOccurrences(of: "func search", with: access + " func search")
        session.update(SourceFile(name: "Token.swift", source: restricted))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    }
}

@Test func enumRawValueInvalidation() throws {
    let original = """
        public enum Status: String, CaseIterable {
            case idle, busy = "in-use"
            public var code: String { rawValue }
        }
        """
    let module = NativeModule("State", runtime: true, enumBodies: true)
    var session = Compiler(module: module).makeSession()
    session.update(SourceFile(name: "S", source: original))
    let first = try session.compile(to: .arm64(.linux))
    let change = original.replacingOccurrences(of: "in-use", with: "active")
    session.update(SourceFile(name: "S", source: change))
    let second = try session.compile(to: .arm64(.linux))
    #expect(second.metrics.functionsReused == 0)
    #expect(second.bytes != first.bytes)
    let clean = try Compiler(module: module).compile(change, to: .arm64(.linux))
    #expect(second.bytes == clean)
    let duplicate = original.replacingOccurrences(of: "in-use", with: "idle")
    #expect(throws: CompilerDiagnostic.self) {
        try Compiler(module: module).compile(duplicate, to: .arm64(.linux))
    }
}

@Test(arguments: [
    #"public func bad(_ a: Int) -> String { guard let a else { return "" }; return "\(a)" }"#,
    #"public func bad(_ a: String?) -> String { if let x = a { return x }; return x }"#,
    #"public func bad(_ a: String?) -> String { guard let x = a else { return x }; return x }"#,
    #"public func bad(_ a: String?) -> String { guard let x = a else { }; return x }"#,
    #"public func bad() -> String { "\()" }"#,
    #"public func bad() -> String { "\(1, 2)" }"#,
    #"public func bad() -> String { "\(1" }"#,
    #"public func bad(_ x: [UInt8]) -> String { "\(x)" }"#,
    #"public func bad(_ x: String) -> String { x.removeLast() }"#,
])
func diagnoseInterpolationAndBindings(_ text: String) {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Bad", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(text, to: .arm64(.linux)) }
}

@Test(arguments: [
    "x.map { 0 }",
    "x.map { $1 }",
    "x.map { item in $0 }",
    "x.flatMap { $0 + 1 }",
    "x.map { $0; $0 }",
    "x.map { $0 }.map { item in unknown }",
    "x.map { $0.map { $0 } }",
    "x.map { $0 } + $0",
])
func diagnoseClosure(_ expression: String) {
    let source = "func invalid(_ x: Int32?) -> Int32? { \(expression) }"
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source) }
}

@Test func inlineOptionalClosures() throws {
    let source = """
        func test(_ n: Int32, _ present: Bool) -> Int32 {
            let candidate: Int32? = present ? n : nil
            return candidate.map { 42 / $0 }.flatMap { value in value > 0 ? value : nil } ?? -1
        }
        """
    for profile: Configuration.TypeChecking in [.fast, .compatible, .explicit] {
        let compiler = Compiler(configuration: .init(typeChecking: profile))
        for target: Target in [.wasm, .arm64(.linux)] {
            _ = try compiler.compile(source, to: target)
        }
    }
}

@Test func positionalTupleLabels() throws {
    let source = """
        private struct Coordinates {
            let point: (x: Int, y: Int)
            init(_ point: (Int, Int)) { self.point = point }
        }
        public func coordinateDifference(_ x: Int, _ y: Int) -> Int {
            let location = Coordinates((x, y))
            return location.point.y - location.point.x
        }
        func unnamedPair(_ first: String, _ second: String) -> (String, String) {
            (first, second)
        }
        public func reversedPair(_ first: String, _ second: String) -> String {
            let named: (start: String, end: String) = unnamedPair(first, second)
            let plain: (String, String) = named
            return named.end + plain.0
        }
        """
    for mode in [Configuration.TypeChecking.fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode), module: NativeModule("Points", runtime: true))
        _ = try compiler.compile(source, to: .arm64(.linux))
        _ = try compiler.compile(source, to: .arm64(.macOS))
        for invalid in [
            "func f(_ p: (Int, Bool)) -> (x: Int, y: Int) { p }",
            "func f(_ p: (Int, Int, Int)) -> (x: Int, y: Int) { p }",
            "func f(_ p: (a: Int, b: Int)) -> (x: Int, y: Int) { p }",
            "func f(_ p: (x: Int, y: Int)) -> (y: Int, x: Int) { p }"
        ] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
        }
    }
}

@Test func managedTupleBindings() throws {
    let source = #"""
        public func size(_ value: Int) -> String {
            let (unit, shift) = value >= 1 << 30 ? ("GB", 30) : ("MB", 20)
            return "\(value >> shift) \(unit)"
        }
        """#
    let module = NativeModule("Labels", runtime: true)
    for mode: Configuration.TypeChecking in [.fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode), module: module)
        _ = try compiler.compile(source, to: .arm64(.linux))
        _ = try compiler.compile(source, to: .arm64(.macOS))
    }
    let explicit = Compiler(configuration: .init(typeChecking: .explicit), module: module)
    #expect(throws: CompilerDiagnostic.self) { try explicit.compile(source, to: .arm64(.linux)) }
}

@Test(arguments: [
    #"let (a, b) = flag ? (s, 1) : (s, false)"#,
    #"let (a, b) = flag ? (s, 1) : (s, 2, s)"#,
    #"let (a, b) = flag ? (s, 1) : (s, b)"#,
    #"let (a, a) = (s, 1)"#,
    #"let a = String(s.split(separator: "//").first ?? "")"#,
    #"let a = String(s.split(separator: "/", maxSplits: 1).first ?? "")"#,
    #"let a = String(s.split(separator: "/").first ?? s)"#,
])
func rejectMalformedTupleOrSplit(_ binding: String) {
    let source = "public func f(_ s: String, _ flag: Bool) -> String { \(binding); return s }"
    let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("Bad", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
}

@Test func staticEnumValues() throws {
    let original = #"""
        public enum Kind: String, CaseIterable, Sendable {
            case new, old = "old-name"
            public var code: String { rawValue }
            public static let previous = "legacy"
            public static var names: [String] { allCases.map(\.rawValue) + [previous] }
        }
        """#
    let module = NativeModule("Tags", runtime: true, enumBodies: true)
    for mode in [Configuration.TypeChecking.explicit, .fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode), module: module)
        var session = compiler.makeSession()
        let target = Target.arm64(.linux)
        session.update(SourceFile(name: "K.swift", source: original))
        let first = try session.compile(to: target)
        let interface = session.moduleInterface
        let api = try #require(interface)
        #expect(api.exports.map(\.parameters) == [["Int32"], [], []])
        #expect(api.exports.map(\.result) == ["String", "String", "[String]"])
        for (from, to) in [("old-name", "old-id"), ("legacy", "earlier value on the wire")] {
            let updated = original.replacingOccurrences(of: from, with: to)
            session.update(SourceFile(name: "K.swift", source: updated))
            let incremental = try session.compile(to: target)
            #expect(incremental.bytes != first.bytes)
            let clean = try compiler.compile(updated, to: target)
            #expect(incremental.bytes == clean)
        }
        for bad in [
            original.replacingOccurrences(of: ", CaseIterable", with: ""),
            original.replacingOccurrences(of: #"\.rawValue"#, with: #"\.code"#),
            original.replacingOccurrences(of: "let previous", with: "let previous: Int"),
            original.replacingOccurrences(of: "let previous", with: "let allCases"),
            original.replacingOccurrences(of: "let previous", with: "let old"),
            original.replacingOccurrences(of: "let previous", with: "var previous"),
            original.replacingOccurrences(of: #""legacy""#, with: "makeValue()"),
        ] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
        }
    }
}

@Test func requireStringDefault() {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Bad", runtime: true))
    let text = #"public func test(_ x: String) -> Int { switch x { case "a": return 1 } }"#
    do {
        _ = try compiler.compile(text, to: .arm64(.linux))
        Issue.record("accepted non-exhaustive String switch")
    } catch {
        #expect(String(describing: error).contains("String switch requires a default case"))
    }
    for input in [#"String(x[..<1])"#, #"String(x[0...])"#, #"x.firstIndex(of: "ab")"#] {
        let source = "public func test(_ x: String) -> String { let result = \(input); return x }"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
    }
}

@Test func exportedRawEnumsWithoutFunctionSlots() throws {
    let source = #"public enum Place: String, Codable, Sendable { case local, remote = "remote-machine" }"#
    let module = NativeModule("Network", runtime: true)
    let compiler = Compiler(module: module)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Place.swift", source: source))
    let target = Target.arm64(.linux)
    let first = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 3)
    #expect(api.exports.isEmpty)
    let text = try api.swiftDeclarations()
    #expect(text.contains("Swift.Codable"))
    #expect(text.contains("public init?(rawValue: Swift.String)"))
    #expect(!text.contains("remote-machine"))
    let data = try JSONEncoder().encode(api)
    #expect(try JSONDecoder().decode(ModuleInterface.self, from: data).swiftDeclarations() == text)
    let changed = source.replacingOccurrences(of: "remote-machine", with: "other-machine")
    session.update(SourceFile(name: "Place.swift", source: changed))
    let second = try session.compile(to: target)
    #expect(first.bytes != second.bytes)
    #expect(try compiler.compile(changed, to: target) == second.bytes)
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source + "\npublic typealias X = Int", to: target) }
    for invalid in [
        "public enum Phase: String, Codable { case only }",
        "public enum Phase: Codable, String { case one, two }",
        "enum Phase: String, Hashable { case one, two; var hashValue: Int { 0 } }",
        "enum Phase: String { case one, two }; extension Phase { var hashValue: Int { 0 } }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
}

@Test func keyedStructSignatures() throws {
    let source = """
        public struct Pair: Codable, Hashable {
            public var x: Int
            public var y: Int
            public init(x: Int, y: Int) { self.x = y; self.y = x }
        }
        """
    let module = NativeModule("Values", runtime: true)
    let compiler = Compiler(module: module)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Pair.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 4)
    #expect(try api.swiftDeclarations().contains("@frozen public struct"))
    let symbols = try session.definitions()
    #expect(symbols == [["$s6Values4PairV1x1yACSi_SitcfC"]])
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    for replacement in [
        "public var x: Int?",
        "public var x: Int = unknown()",
        "public let x: Int = 1",
        "var x: Int",
        "public var x: Int\n    private enum CodingKeys: String, CodingKey { case x }",
        "public var x: Int\n    private enum CodingKeys: String, CodingKey { case z, y }",
        "public var x: Int\n    enum CodingKeys: String { case x, y }",
    ] {
        let invalid = source.replacingOccurrences(of: "public var x: Int", with: replacement)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func nullableStringWitnessLayout() throws {
    let source = """
        public struct Revision: Codable, Equatable, Sendable {
            public var first: String?
            public var second: String?
            public var fixed: Bool
            public init(first: String? = nil, second: String? = nil, fixed: Bool = false) {
                self.first = first
                self.second = second
                self.fixed = fixed
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    var session = compiler.makeSession()
    let file = "Revision.swift"
    session.update(SourceFile(name: file, source: source))
    let first = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 93)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.components(separatedBy: "Swift.String? = nil").count == 3)
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (from, to) in [("\"version\":93", "\"version\":10"),
                       ("\"optional\":0", "\"optional\":0,\"optionalRealMask\":1"),
                       ("\"nullableStrings\":3", "\"nullableStrings\":7"),
                       ("\"nullableStrings\":3", "\"nullableStrings\":2")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(bad != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
    // A required reference takes priority even when it comes last.
    let required = source.replacingOccurrences(of: "second: String? = nil", with: "second: String")
        .replacingOccurrences(of: "var second: String?", with: "var second: String")
    session.update(SourceFile(name: file, source: required))
    let next = try session.compile(to: .arm64(.linux))
    #expect(first.bytes != next.bytes)
    let changed = session.moduleInterface
    #expect(changed?.version != 93)
    session.update(SourceFile(name: file, source: source))
    let restored = try session.compile(to: .arm64(.linux))
    #expect(restored.bytes == first.bytes)

    // The failable Swift wrapper would turn a failed conversion into a
    // successful Revision with two nil strings and a false flag.
    let packet = """
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        extension Revision {
            public init?(packet: Packet) {
                guard case .text(let text) = packet else { return nil }
                self.init(first: text, second: "", fixed: false)
            }
        }
        """
    let compatible = Compiler(configuration: .init(typeChecking: .compatible),
                              module: NativeModule("Model", runtime: true))
    _ = try compatible.compile(required + "\n" + packet, to: .arm64(.linux))
    do {
        _ = try compatible.compile(source + "\n" + packet, to: .arm64(.linux))
        Issue.record("published a failable initializer without a distinct failure representation")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.message == "failable initializer needs a required reference to represent failure")
    }

    // Changing the access level can keep a conversion local to FTLS.
    // A stock primary file must not see a wrapper that returns a wrong value.
    var local = compatible.makeSession()
    local.update(SourceFile(name: "Conversion.swift", source:
        packet.replacingOccurrences(of: "public init?", with: "init?")))
    for model in [source, required, source] {
        local.update(SourceFile(name: file, source: model))
        let artifact = try local.compile(to: .arm64(.linux))
        let notes = local.entryPointNotes
        let symbol = "$s5Model8RevisionV6packetACSgAA6PacketO_tcfC"
        let object = String(decoding: artifact.bytes, as: UTF8.self)
        #expect(object.contains(symbol + "\0") == (model == required))
        if model == required {
            #expect(notes.isEmpty)
        } else {
            #expect(notes.count == 1)
            let note = try #require(notes.first)
            #expect(note.file == "Conversion.swift")
            #expect(note.message.contains("Revision.init(packet:) has no Swift entry point"))
            #expect(note.message.contains(symbol))
        }
    }
}

@Test func managedRecordSignatures() throws {
    let source = #"""
        public struct Letter: Codable, Hashable {
            public var number: Int
            public let title: String
            public var body: String
            public init(number: Int, title: String, body: String = "") {
                self.number = number
                self.title = title
                self.body = body
            }
        }
        """#
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Letter.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 5)
    let encoded = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: encoded)
    #expect(decoded == api)
    let declarations = try decoded.swiftDeclarations()
    #expect(declarations.contains("public let `title`: Swift.String"))
    #expect(declarations.contains("Swift.String = \"\""))
    // Reject a downgraded format even if the integer-only fields appear plausible.
    var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["version"] = 4
    let invalid = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    // A later required String supplies the spare word when the first is nullable.
    let leading = source.replacingOccurrences(of: "title: String", with: "title: String?")
    _ = try compiler.compile(leading, to: .arm64(.linux))
    let allNullable = leading.replacingOccurrences(of: "body: String = \"\"", with: "body: String? = nil")
        .replacingOccurrences(of: "var body: String", with: "var body: String?")
    // The first optional object word can supply nonzero spare values.
    // It is at offset 16 here, after an Int and the title's payload.
    _ = try compiler.compile(allNullable, to: .arm64(.linux))
    let unsupported = allNullable.replacingOccurrences(of: "number: Int", with: "number: Int?")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(unsupported, to: .arm64(.linux)) }
    let literal = source.replacingOccurrences(of: "body: String = \"\"", with: "body: String = \"text\"")
    session.update(SourceFile(name: "Letter.swift", source: literal))
    _ = try session.compile(to: .arm64(.linux))
    let latest = session.moduleInterface
    let updated = try #require(latest)
    #expect(updated.version == 68)
    let revised = try updated.swiftDeclarations()
    #expect(revised.contains("Swift.String = \"text\""))
    let stored = source.replacingOccurrences(of: "var body: String", with: "var body: String = \"\"")
    _ = try compiler.compile(stored, to: .arm64(.linux))
    for (from, to) in [
        ("number: Int", "number: UInt?"),
        ("body: String = \"\"", "body: String = \"a\\nb\""),
        ("title: String", "title: UInt"),
        ("var body: String", "var body: String = 1"),
    ] {
        let bad = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: .arm64(.linux)) }
    }
}

@Test func storedDecodingDefaults() throws {
    let source = """
        public struct Paths: Codable, Equatable {
            public var folder: String
            public var paths: [String]
            public static let root = "a long default folder value"
            public static let fallback = ["a", "the second default path", "a"]
            public init(folder: String = Paths.root, paths: [String] = Paths.fallback) {
                self.folder = folder
                self.paths = paths
            }
            enum CodingKeys: String, CodingKey { case folder, paths }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? Self.root
                paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? Paths.fallback
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    let file = SourceFile(name: "Paths.swift", source: source)
    session.update(file)
    let initial = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 100)
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (old, new) in [("\"version\":100", "\"version\":99"),
                       ("\"storedFallback\":\"root\"", "\"storedFallback\":\"fallback\""),
                       ("\"storedFallback\":\"fallback\"", "\"storedFallback\":\"unknown\"")] {
        let text = json.replacingOccurrences(of: old, with: new)
        #expect(text != json)
        let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(text.utf8))
        #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    }
    try session.emitObjects { name, bytes in
        #expect(name == file.name)
        #expect(String(decoding: bytes, as: UTF8.self).contains("ftls1_record_decodeStored\0"))
    }
    for (old, new) in [("Self.root", "Other.root"), ("Self.root", "Self.fallback"),
                       ("Paths.fallback", "Paths.unknown"), ("Self.root", "Self.root.lowercased()"),
                       ("Self.root", "Self.root + \"!\"")] {
        let edited = source.replacingOccurrences(of: old, with: new)
        session.update(SourceFile(name: file.name, source: edited))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    let shadowed = source.replacingOccurrences(of: "let c =", with: "let Paths =")
        .replacingOccurrences(of: "try c.", with: "try Paths.")
    session.update(SourceFile(name: file.name, source: shadowed))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    let literal = source.replacingOccurrences(of: "Self.root", with: "\"\"")
        .replacingOccurrences(of: "?? Paths.fallback", with: "?? []")
    session.update(SourceFile(name: file.name, source: literal))
    let changed = try session.compile(to: target)
    #expect(!String(decoding: changed.bytes, as: UTF8.self).contains("ftls1_record_decodeStored"))
    session.update(file)
    let restored = try session.compile(to: target)
    #expect(restored.bytes == initial.bytes)
}

@Test func storedArgumentGetters() throws {
    let source = """
        public struct Paths: Codable, Equatable {
            public var folder: String
            public var paths: [String]
            public static let root = "a long default folder value"
            public static let fallback = ["a", "the second default path", "a"]
            public init(folder: String = Paths.root, paths: [String] = Paths.fallback) {
                self.folder = folder
                self.paths = paths
            }
        }
        """
    let client = SourceFile(name: "Use.swift", source: """
        public func readDefault() -> [String] {
            Paths().paths
        }
        public func nameOfDefault() -> String {
            Paths().folder
        }
        """)
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    let file = SourceFile(name: "Paths.swift", source: source)
    session.update(client)
    session.update(file)
    let initial = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 99)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("= `Paths`.`root`"))
    #expect(declarations.contains("= `Paths`.`fallback`"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    let old = json.replacingOccurrences(of: "\"version\":99", with: "\"version\":98")
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(old.utf8))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let caller = try #require(objects[client.name])
    let owner = try #require(objects[file.name])
    for symbol in ["4rootSSvgZ", "8fallbackSaySSGvgZ"] {
        #expect(caller.contains("$s5Model5PathsV" + symbol + "\0"))
        #expect(!caller.contains(symbol + "_ftls"))
    }
    for suffix in ["_", "0_"] {
        #expect(owner.contains("$s5Model5PathsV6folder5pathsACSS_SaySSGtcfcfA" + suffix + "\0"))
    }
    for invalid in ["Other.root", "Paths.missing", "Paths.fallback", "Paths().folder"] {
        let edited = source.replacingOccurrences(of: "Paths.root", with: invalid)
        session.update(SourceFile(name: file.name, source: edited))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    let edited = SourceFile(name: file.name, source: source.replacingOccurrences(of: "Paths.", with: "Self."))
    session.update(edited)
    let changed = try session.compile(to: target)
    let fresh = try compiler.compile(sources: [client, edited], to: target)
    #expect(changed.bytes == fresh.bytes)
    session.update(file)
    let restored = try session.compile(to: target)
    #expect(restored.bytes == initial.bytes)
}

@Test func directListOptionalGetter() throws {
    let model = """
        public struct Folder: Codable, Equatable {
            public var label: String
            public var paths: [String]
            public init(label: String, paths: [String]) {
                self.label = label
                self.paths = paths
            }
            public var hint: String? {
                if paths.isEmpty { return nil }
                return label
            }
        }
        """
    let client = SourceFile(name: "Use.swift", source: """
        public func testGetter(_ s: String, _ a: [String]) -> String? {
            Folder(label: s, paths: a).hint
        }
        """)
    var session = Compiler(module: NativeModule("Model", runtime: true)).makeSession()
    session.update(client)
    session.update(SourceFile(name: "Paths.swift", source: model))
    _ = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 101)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("Swift.String? { get }"))
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    for name in ["Paths.swift", "Use.swift"] {
        let object = try #require(objects[name])
        #expect(object.contains("$s5Model6FolderV4hintSSSgvg\0"))
        #expect(!object.contains("4hintSSSgvg_ftls"))
    }
    let invalid = model.replacingOccurrences(of: "return label", with: "return paths")
    session.update(SourceFile(name: "Paths.swift", source: invalid))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
}

@Test func directStringLists() throws {
    let source = """
        public struct Folder: Codable, Equatable {
            public var label: String
            public var paths: [String]
            public init(label: String, paths: [String]) {
                self.label = label
                self.paths = paths
            }
        }
        public struct Group: Codable, Equatable {
            public var paths: [String]
            public var label: String
            public var other: [String]
            public init(paths: [String], label: String, other: [String]) {
                self.paths = paths
                self.label = label
                self.other = other
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Collections", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Lists.swift", source: source))
    let first = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 98)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public var `other`: [Swift.String]"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    let old = json.replacingOccurrences(of: "\"version\":98", with: "\"version\":97")
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(old.utf8))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    for invalid in ["[String]?", "[String:String]", "[Int]"] {
        let edit = source.replacingOccurrences(of: "paths: [String]", with: "paths: " + invalid)
        session.update(SourceFile(name: "Lists.swift", source: edit))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    }
    session.update(SourceFile(name: "Lists.swift", source: source))
    let recovered = try session.compile(to: .arm64(.linux))
    #expect(first.bytes == recovered.bytes)
}

@Test func directStringListAndBool() throws {
    let source = """
        public struct Catalog: Equatable, Sendable {
            public var title: String
            public var names: [String]
            public var active: Bool
            public init(title: String, names: [String], active: Bool = true) {
                self.title = title
                self.names = names
                self.active = active
            }
        }
        public struct Selection: Equatable, Sendable {
            public let enabled: Bool
            public let elements: [String]
            public let name: String
            public init(enabled: Bool = false, elements: [String] = [], name: String) {
                self.enabled = enabled
                self.elements = elements
                self.name = name
            }
        }
        public struct Batch: Equatable {
            public var icons: [String]
            public var visible: Bool
            public var label: String
            public init(icons: [String] = ["first", "a longer default value"], visible: Bool, label: String) {
                self.icons = icons
                self.visible = visible
                self.label = label
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Collections", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Catalog.swift", source: source))
    let first = try session.compile(to: .arm64(.linux))
    let symbols = String(decoding: first.bytes, as: UTF8.self)
    #expect(symbols.contains("$s11Collections7CatalogV5title5names6activeACSS_SaySSGSbtcfcfA1_\0"))
    #expect(symbols.contains("$s11Collections9SelectionV7enabled8elements4nameACSb_SaySSGSStcfcfA_\0"))
    #expect(symbols.contains("$s11Collections9SelectionV7enabled8elements4nameACSb_SaySSGSStcfcfA0_\0"))
    #expect(symbols.contains("$s11Collections5BatchV5icons7visible5labelACSaySSG_SbSStcfcfA_\0"))
    #expect(symbols.contains("ftls1_strings_literal\0"))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 139)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public init(`title`: Swift.String, `names`: [Swift.String], `active`: Swift.Bool = true)"))
    #expect(declarations.contains("`enabled`: Swift.Bool = false, `elements`: [Swift.String] = []"))
    #expect(declarations.contains("`icons`: [Swift.String] = [\"first\", \"a longer default value\"]"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (before, after) in [
        ("\"version\":139", "\"version\":137"),
        ("\"trueDefaults\":4", "\"trueDefaults\":2"),
        ("\"booleans\":4", "\"booleans\":2"),
        ("\"element\":\"String\"", "\"element\":\"Int\""),
        ("\"parameters\":[0,1,2]", "\"parameters\":[2,1,0]"),
    ] {
        let invalid = json.replacingOccurrences(of: before, with: after)
        #expect(invalid != json)
        let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    }
    for (before, after) in [
        ("names: [String]", "names: [String]?"),
        ("names: [String]", "names: [Int]"),
        ("active: Bool", "active: Bool?"),
        ("title: String", "title: String?"),
        ("title: String, names:", "title: String, other names:"),
        ("active: Bool = true", "active: Bool = 7"),
        ("self.active = active", ""),
        ("public var title: String", """
            public var title: String
            public init(title: String, names: [String]) {
                self.title = title
                self.names = names
                self.active = false
            }
            """),
    ] {
        let edit = source.replacingOccurrences(of: before, with: after)
        session.update(SourceFile(name: "Catalog.swift", source: edit))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    }
    session.update(SourceFile(name: "Catalog.swift", source: source))
    let recovered = try session.compile(to: .arm64(.linux))
    #expect(first.bytes == recovered.bytes)
}

@Test func keyedDecoderRequiresMatchingReads() throws {
    let code = """
        public struct Row: Codable {
            public var key: String
            public var label: String
            public var items: [String]
            public init(key: String, label: String, items: [String]) {
                self.key = key
                self.label = label
                self.items = items
            }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                key = try c.decode(String.self, forKey: .key)
                label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
                items = try c.decodeIfPresent([String].self, forKey: .items) ?? []
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    _ = try compiler.compile(code, to: .arm64(.linux))
    let marker = "public init(from decoder:"
    let keys = "enum CodingKeys: String, CodingKey { case key, label, items }"
    let explicit = code.replacingOccurrences(of: marker, with: keys + "\n    " + marker)
    _ = try compiler.compile(explicit, to: .arm64(.linux))
    let renamed = explicit.replacingOccurrences(of: "case key, label, items", with: "case key, label = \"name\", items = \"list\"")
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Row.swift", source: renamed))
    let initial = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 97)
    _ = try api.swiftDeclarations()
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    let old = json.replacingOccurrences(of: "\"version\":97", with: "\"version\":96")
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(old.utf8))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    for invalidKeys in [
        "enum CodingKeys: String, CodingKey { case key, items, label }",
        "enum CodingKeys: String, CodingKey { case key, label }",
        "enum CodingKeys: String, CodingKey { case key, label, extra }",
        "enum CodingKeys: String, CodingKey { case key, label = \"key\", items }",
        "enum CodingKeys: String { case key, label, items }",
        "public " + keys,
    ] {
        let invalid = explicit.replacingOccurrences(of: keys, with: invalidKeys)
        session.update(SourceFile(name: "Row.swift", source: invalid))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    }
    session.update(SourceFile(name: "Row.swift", source: explicit))
    let edited = try session.compile(to: .arm64(.linux))
    let clean = try compiler.compile(sources: [SourceFile(name: "Row.swift", source: explicit)], to: .arm64(.linux))
    #expect(edited.bytes != initial.bytes && edited.bytes == clean.bytes)
    session.update(SourceFile(name: "Row.swift", source: renamed))
    let recovered = try session.compile(to: .arm64(.linux))
    #expect(recovered.bytes == initial.bytes)
    for (from, to) in [
        ("forKey: .key", "forKey: .label"), ("let c =", "let label ="),
        ("[String].self", "[Int].self"), ("CodingKeys.self", "OtherKeys.self"),
        ("?? \"\"", "?? \"default\""), ("try c.decode(", "try? c.decode("),
        ("label = try c", "key = try c"), ("?? []", "?? [key]"),
    ] {
        let invalid = code.replacingOccurrences(of: from, with: to)
        #expect(invalid != code)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
        let withKeys = renamed.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(withKeys, to: .arm64(.linux)) }
    }
}

@Test func nestedStringLayoutValidation() throws {
    let source = """
        public struct Node: Codable {
            public var key: String
            public var label: String
            public var path: String
            public init(key: String, label: String, path: String) {
                self.key = key
                self.label = label
                self.path = path
            }
        }
        public struct Edge: Codable {
            public var name: String
            public var source: Node
            public var target: Node
            public var weight: Int
            public init(name: String, source: Node, target: Node, weight: Int = 17) {
                self.name = name
                self.source = source
                self.target = target
                self.weight = weight
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Network", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Edge.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    let data = try JSONEncoder().encode(api)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(try restored.swiftDeclarations().contains("Swift.Int = 17"))
    let json = String(decoding: data, as: UTF8.self)
    for width in [4, Int.max] {
        let changed = json.replacingOccurrences(of: #""count":3"#, with: #""count":"# + String(width))
        #expect(changed != json)
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
}

@Test func recordFieldLimit() throws {
    func source(_ count: Int) -> String {
        let fields = (1..<count).map { "v\($0)" }
        return """
            public struct Limit: Codable {
                public let title: String
                \(fields.map { "public let \($0): Int" }.joined(separator: "\n"))
                public init(title: String, \(fields.map { "\($0): Int" }.joined(separator: ", "))) {
                    self.title = title
                    \(fields.map { "self.\($0) = \($0)" }.joined(separator: "\n"))
                }
            }
            """
    }
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source(128), to: .arm64(.linux)) }
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Limit.swift", source: source(127)))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    _ = try api.swiftDeclarations()
    let data = try JSONEncoder().encode(api)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var records = try #require(object["wordRecords"] as? [[String: Any]])
    var fields = try #require(records[0]["fields"] as? [String])
    fields.append("v127")
    records[0]["fields"] = fields
    object["wordRecords"] = records
    let invalid = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
}

@Test func largeNonLeafStackSlots() throws {
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    // The temporary String and Int slots exceed 32 KiB before reuse.
    let body = String(repeating: "n = n &+ s.count\n", count: 1600)
    let source = """
        public func total(_ s: String, _ start: Int) -> Int {
            var n: Int = start
            \(body)
            while n < 0 { n = n &+ s.count }
            return n
        }
        """
    _ = try compiler.compile(source, to: .arm64(.linux))
}

@Test func sparseRecordBoundaries() throws {
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    let props = (0..<84).map { "public var v\($0): String?" }.joined(separator: "\n")
    let source = """
        public struct Sparse: Codable {
            public var name: String
            \(props)
            public var n: Int?
            public init(name: String) { self.name = name }
        }
        """
    _ = try compiler.compile(source, to: .arm64(.linux))
    // Passing 256 lanes is valid when only the first field is supplied.
    let wider = source.replacingOccurrences(of: "n: Int?", with: "n: String?")
    _ = try compiler.compile(wider, to: .arm64(.linux))
    // 2 + 44 * 3 + 2 * (1 + 2 + 60 * 3) = 500 lanes.
    func fields(_ count: Int) -> String {
        (0..<count).map { "public var item\($0): String?" }.joined(separator: "\n")
    }
    let full = """
        public struct Content: Codable {
            public var title: String
            \(fields(60))
            public init(title: String) { self.title = title }
        }
        public struct Container: Codable {
            public var title: String
            \(fields(44))
            public var first: Content?
            public var second: Content?
            public init(title: String) { self.title = title }
        }
        """
    _ = try compiler.compile(full, to: .arm64(.linux))
    // Make the last scalar field in Container one lane narrower (499),
    // then add a two-lane field to cross the limit by exactly one.
    let last = try #require(full.range(of: "item43: String?", options: .backwards))
    let below = full.replacingCharacters(in: last, with: "item43: Int?")
    _ = try compiler.compile(below, to: .arm64(.linux))
    let above = below.replacingOccurrences(of: "public var second:", with: "public var extra: Int?\npublic var second:")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(above, to: .arm64(.linux)) }
    let tooWide = full.replacingOccurrences(of: "public var second:", with: "public var extra: Int?\npublic var second:")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(tooWide, to: .arm64(.linux)) }
    // The same result with all parameters explicit exceeds the ARM64
    // wrapper's immediate stack adjustment, despite fitting 256 lanes.
    let names = (0..<84).map { "v\($0)" }
    let parameters = names.map { "\($0): String?" }.joined(separator: ", ")
    let assignments = names.map { "self.\($0) = \($0)" }.joined(separator: "\n")
    let crowded = source.replacingOccurrences(of: "name: String) { self.name = name }",
        with: "name: String, \(parameters), n: Int?) { self.name = name\n\(assignments)\nself.n = n }")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(crowded, to: .arm64(.linux)) }
}

@Test(arguments: [247, 248, 249, 455, 457, 499, 500, 501])
func payloadGetterWidths(_ width: Int) throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Wire", runtime: true))
    // A required String, one or two optional children (183 lanes each),
    // then enough optional scalar fields to reach the requested width.
    let children = width > 400 ? 2 : 1
    let rest = width - 2 - 183 * children
    let numbers = (0...2).first { (rest - 2 * $0).isMultiple(of: 3) }!
    let strings = (rest - numbers * 2) / 3
    let source = """
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        public struct Details: Codable {
            public var label: String
            \((0..<60).map { "public var item\($0): String?" }.joined(separator: "\n"))
            public init(label: String) { self.label = label }
        }
        public struct Message: Codable {
            public var label: String
            \((0..<children).map { "public var child\($0): Details?" }.joined(separator: "\n"))
            \((0..<numbers).map { "public var number\($0): Int?" }.joined(separator: "\n"))
            \((0..<strings).map { "public var item\($0): String?" }.joined(separator: "\n"))
            public init(label: String) { self.label = label }
        }
        """
    let getter = """
        extension Message {
            var packet: Packet { .text(item\(strings - 1) ?? label) }
        }
        """
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Message.swift", source: source))
    session.update(SourceFile(name: "Get.swift", source: getter))
    if width > 500 {
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
        return
    }
    let symbol = "$s4Wire7MessageV6packetAA6PacketOvg"
    let object = try session.compile(to: target)
    let notes = session.entryPointNotes
    #expect(notes.isEmpty)
    #expect(String(decoding: object.bytes, as: UTF8.self).contains(symbol + "\0"))
    if width == 500 {
        // All 500 words here are integer arguments. Eight fit in registers.
        // The final spill must copy slot 499 into 491 without truncating
        // either scaled offset. LDR X9, [SP, #3992] then STR X9, [SP, #3928].
        let lastSpill = Data([0xe9, 0xcf, 0x47, 0xf9, 0xe9, 0xaf, 0x07, 0xf9])
        #expect(Data(object.bytes).range(of: lastSpill) != nil)
    }
    let exposed = getter.replacingOccurrences(of: "var packet:", with: "public var packet:")
    session.update(SourceFile(name: "Get.swift", source: exposed))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect((api.version == 94) == (width > 248))
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public var `packet`: `Packet` { get }"))
    if width > 248 {
        let conversion = """
            extension Message {
                public init?(packet: Packet) {
                    guard case .text(let s) = packet else { return nil }
                    self.init(label: s)
                }
            }
            """
        session.update(SourceFile(name: "Init.swift", source: conversion))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
}

@Test func wideRecordInterfaceRoundTrip() throws {
    let fields = (0..<70).map { "v\($0)" }
    let source = """
        public struct Large: Codable {
            public var name: String
            \(fields.map { "public var \($0): Int" }.joined(separator: "\n"))
            public var count: Int?
            public init(name: String, \(fields.map { "\($0): Int" }.joined(separator: ", ")), count: Int? = nil) {
                self.name = name
                \(fields.map { "self.\($0) = \($0)" }.joined(separator: "\n"))
                self.count = count
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Large.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    #expect(restored == api)
    let declarations = try restored.swiftDeclarations()
    #expect(declarations.contains("public var `v69`: Swift.Int"))
    #expect(declarations.contains("Swift.Int? = nil"))
}

@Test func recursiveRecordArrayRequiresSelfSubstitution() {
    let source = """
        public struct Tree: Codable, Hashable {
            public var label: String
            public var note: String?
            public var kids: [Tree]
            public init(label: String, note: String? = nil, kids: [Tree] = []) {
                self.label = label
                self.note = note
                self.kids = kids
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
}

@Test func packedBooleanRecordLayout() throws {
    let source = """
        public struct Packed: Codable {
            public let name: String
            public let first: Bool
            public let second: Bool
            public let body: String
            public init(name: String, first: Bool, second: Bool, body: String) {
                self.name = name
                self.first = first
                self.second = second
                self.body = body
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Packed.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 15)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public let `first`: Swift.Bool"))
    #expect(declarations.contains("public let `second`: Swift.Bool"))
}

@Test func publicRawEnumMembers() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Network", runtime: true))
    let source = """
        public enum Route: String {
            case local, remote
            public var title: String { "Route" }
            public func accepts(_ text: String, limit: Int) -> Bool { limit > 0 }
        }
        """
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Route.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 6)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("@frozen public enum `Route`"))
    #expect(text.contains("public var `title`: Swift.String { get }"))
    #expect(text.contains("public func `accepts`(_ p0: Swift.String, `limit` p1: Swift.Int) -> Swift.Bool"))
    for extra in [
        "public var allCases: Bool { false }",
        "public var value: Double { 1.0 }",
        "public func transform(_ x: Int = 1) -> Int { x }",
        "public func count(_ x: String, b: String, c: String, d: String) -> Int { 1 }",
    ] {
        let invalid = "public enum Route: String { case local, remote\n\(extra)\n}"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func nestedRawFieldInterface() throws {
    let source = """
        public struct Ticket: Codable, Hashable, Sendable {
            public enum Phase: String, Codable, Sendable { case opened, closed = "finished" }
            public var title: String
            public var phase: Phase
            public init(title: String, phase: Phase) { self.title = title; self.phase = phase }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Ticket.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 7)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("public var `phase`: `Phase`"))
    #expect(text.contains("extension `Ticket`.`Phase` : Swift.RawRepresentable"))
    #expect(!text.contains("finished"))
    for (from, to) in [
        ("public enum", "enum"),
        ("String, Codable", "String"),
        ("phase: Phase", "phase: Phase?"),
        ("case opened", "case opened = \"finished\""),
    ] {
        let bad = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: .arm64(.linux)) }
    }
}

@Test func importedNestedRawFieldInterface() throws {
    let definition = """
        public struct Ticket: Codable, Hashable, Sendable {
            public enum Phase: String, Codable, Sendable { case opened, closed = "finished" }
            public var title: String
            public var phase: Phase
            public init(title: String, phase: Phase) { self.title = title; self.phase = phase }
        }
        """
    let source = """
        import Values
        public struct Match: Sendable, Equatable {
            public let group: String
            public let key: String
            public let phase: Ticket.Phase
            public let label: String
            public init(group: String, key: String, phase: Ticket.Phase, label: String) {
                self.group = group; self.key = key; self.phase = phase; self.label = label
            }
        }
        """
    func emit(_ name: String, _ sources: [String], _ imports: [ModuleInterface] = []) throws -> ModuleInterface {
        let module = NativeModule(name, dependencies: imports, runtime: true)
        var session = Compiler(module: module).makeSession()
        for (i, text) in sources.enumerated() {
            session.update(SourceFile(name: "Unit\(i).swift", source: text))
        }
        _ = try session.compile(to: .arm64(.linux))
        let snapshot = session.moduleInterface
        return try #require(snapshot)
    }
    let values = try emit("Values", [definition])
    let matches = try emit("Matches", [source], [values])
    let api = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(matches))
    #expect(api.version == 138)
    let text = try api.swiftDeclarations()
    #expect(text.contains("import Values\n"))
    #expect(text.contains("public let `phase`: `Values`.`Ticket`.`Phase`"))
    let invisible = source.replacingOccurrences(of: "import Values", with: "")
    let other = try emit("Other", [definition])
    #expect(throws: CompilerDiagnostic.self) { try emit("Matches", ["import Values", invisible], [values]) }
    #expect(throws: CompilerDiagnostic.self) { try emit("Matches", ["import Other\n" + source], [other, values]) }
    #expect(throws: CompilerDiagnostic.self) { try emit("Matches", [source, "typealias Ticket = Int"], [values]) }
    let client = "import Matches\npublic func one() -> Int { 1 }"
    _ = try emit("Client", [client], [api, values])
    #expect(throws: CompilerDiagnostic.self) { try emit("Client", [client], [api]) }
    let changed = definition.replacingOccurrences(of: "case opened, closed = \"finished\"", with: "case closed, opened")
    let stale = try emit("Values", [changed])
    #expect(throws: CompilerDiagnostic.self) { try emit("Client", [client], [api, stale]) }
    let renamed = try emit("Values", [definition.replacingOccurrences(of: "finished", with: "done")])
    #expect(throws: CompilerDiagnostic.self) { try emit("Client", [client], [api, renamed]) }
    for replacement in [
        source.replacingOccurrences(of: "let phase", with: "var phase"),
        source.replacingOccurrences(of: "Ticket.Phase", with: "Ticket.Phase?"),
        source.replacingOccurrences(of: "label: String", with: "label: Ticket.Phase"),
        source.replacingOccurrences(of: "Equatable", with: "Hashable"),
        source.replacingOccurrences(of: "Sendable,", with: "Sendable, Codable,"),
        source.replacingOccurrences(of: "phase: Ticket.Phase,", with: "phase: String,"),
        source + "\npublic func unwrap(_ hit: Match) -> Ticket.Phase { hit.phase }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try emit("Matches", [replacement], [values]) }
    }

    let encoded = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (field, bad) in [
        (#""definingModule":"Values""#, #""definingModule":"Matches""#),
        (#""definingModule":"Values""#, #""definingModule":"Swift""#),
        (#""external":true"#, #""external":false"#),
        (#""name":"Ticket.Phase""#, #""name":"Phase""#),
        (#""version":138"#, #""version":137"#),
    ] {
        let changed = encoded.replacingOccurrences(of: field, with: bad)
        try #require(changed != encoded)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
}

@Test func rejectPackedDirectRecord() {
    // The discriminator and the following tag fit in the same register.
    // Five private lanes do not imply a Swift indirect return through x8.
    let source = """
        public struct Meter: Codable, Hashable {
            public enum Scale: String, Codable { case low, high }
            public var label: String
            public var level: Double?
            public var scale: Scale?
            public init(label: String, level: Double?, scale: Scale?) {
                self.label = label
                self.level = level
                self.scale = scale
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
}

@Test func publicNumericRecord() throws {
    let source = """
        public struct Rates: Codable, Hashable {
            public var attempts: Int64
            public var amount: Double?
            public init(attempts: Int64 = 0, amount: Double? = nil) {
                self.attempts = attempts
                self.amount = amount
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Rates.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 8)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("`attempts`: Swift.Int64 = 0"))
    #expect(text.contains("`amount`: Swift.Double? = nil"))
    for (from, to) in [
        (" = nil", " = 7.5"),
        (" = 0", " = 1"),
        ("Int64", "Int64?"),
        ("Int64 = 0", "Int = 0"),
    ] {
        let bad = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: .arm64(.linux)) }
    }
}

@Test func identityConformanceInterface() throws {
    let source = """
        public struct Tag: Codable, Identifiable {
            public var name: String
            public var id: String { name }
            public init(name: String) { self.name = name }
        }
        """
    let compiler = Compiler(module: NativeModule("Labels", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Tag.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 9)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("Swift.Identifiable"))
    #expect(text.contains("public typealias ID = Swift.String"))
    #expect(text.contains("public var id: Swift.String { get }"))
    for invalid in ["var id: String { name }", "public var id: Int { 1 }", ""] {
        let bad = source.replacingOccurrences(of: "public var id: String { name }", with: invalid)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: .arm64(.linux)) }
    }
}

@Test func recursiveCollectionDiagnostics() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("TreeTools", runtime: true))
    let source = """
        enum Tree: Equatable {
            case leaf(Int), children([Tree]), attributes([String: Tree])
        }
        public func count(_ n: Int) -> Int {
            var nodes: [Tree] = [.leaf(n)]
            var attrs: [String: Tree] = [:]
            nodes.append(.children(nodes))
            attrs["nodes"] = .children(nodes)
            return attrs.count
        }
        """
    _ = try compiler.compile(source, to: .arm64(.linux))
    for (from, to) in [
        ("var nodes", "let nodes"),
        ("var attrs", "let attrs"),
        ("attrs[\"nodes\"]", "attrs[n]"),
        (".children(nodes)", "n"),
        ("[String: Tree]", "[Int: Tree]"),
        ("children([Tree])", "children(Tree)"),
        ("var attrs: [String: Tree] = [:]", "var attrs: [String: Tree] = []"),
        ("enum Tree", "public enum Tree"),
    ] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func validatePackedPayloadLayout() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Choices", runtime: true))
    let source = """
        public enum Value: Equatable {
            case empty, flag(Bool), number(Double), text(String), list([Value]), table([String: Value])
        }
        public struct Edit: Equatable {
            public enum Limit: Equatable { case count(Int), reset, unknown(Value) }
            public var label: String?
            public var lower: Limit?
            public var upper: Limit?
            public init(label: String? = nil, lower: Limit? = nil, upper: Limit? = nil) {
                self.label = label
                self.lower = lower
                self.upper = upper
            }
        }
        """
    _ = try compiler.compile(source, to: .arm64(.linux))
    let labels = """
        public struct Labels: Codable, Equatable {
            public var key: String
            public var first: String
            public var second: String
            public init(key: String, first: String = "", second: String = "") {
                self.key = key
                self.first = first
                self.second = second
            }
        }
        """
    let mixed = labels + "\n" + source.replacingOccurrences(of: "public var upper:",
        with: "public var labels: Labels?\n    public var upper:")
    // The optional leading String already uses the spare representation.
    // The initializer can be called inside FTLS, but has no Swift wrapper.
    var local = compiler.makeSession()
    local.update(SourceFile(name: "Edit.swift", source: mixed))
    let conversion = """
        extension Edit {
            init?(value: Value) {
                guard case .text(let text) = value else { return nil }
                self.init(label: text)
            }
        }
        """
    for access in ["", "private ", ""] {
        local.update(SourceFile(name: "Conversion.swift", source: access + conversion))
        let pending = local.entryPointNotes
        #expect(pending.isEmpty)
        _ = try local.compile(to: .arm64(.linux))
        let notes = local.entryPointNotes
        #expect(notes.count == (access.isEmpty ? 1 : 0))
        if access.isEmpty {
            let note = try #require(notes.first)
            #expect(note.file == "Conversion.swift" && note.line == 2)
            #expect(note.message.contains("Edit.init(value:) has no Swift entry point"))
            #expect(note.message.contains("$s7Choices4EditV5value"))
        }
    }
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Mixed.swift", source: mixed))
    let artifact = try session.compile(to: .arm64(.linux))
    #expect(String(decoding: artifact.bytes, as: UTF8.self).contains("ftls1_record_equalPackedWithKeys"))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 76)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    #expect(try decoded.swiftDeclarations().contains("var `labels`: `Labels`?"))
    let pair = mixed.replacingOccurrences(of: "public var labels: Labels?",
        with: "public var labels: Labels?\n    public var more: Labels?")
    session.update(SourceFile(name: "Mixed.swift", source: pair))
    _ = try session.compile(to: .arm64(.linux))
    let pairSnapshot = session.moduleInterface
    let pairAPI = try #require(pairSnapshot)
    #expect(pairAPI.version == 82)
    let data = try JSONEncoder().encode(pairAPI)
    let imported = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let declarations = try imported.swiftDeclarations()
    #expect(declarations.contains("var `labels`: `Labels`?"))
    #expect(declarations.contains("var `more`: `Labels`?"))

    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var older = object
    older["version"] = 76
    let mismatched = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: older))
    #expect(throws: CompilerDiagnostic.self) { try mismatched.swiftDeclarations() }

    // Corrupt only the second embedded shape. The first still matches.
    let records = try #require(object["wordRecords"] as? [[String: Any]])
    let i = try #require(records.firstIndex { $0["name"] as? String == "Edit" })
    let first = try #require(records[i]["embedded"] as? [String: Any])
    let firstIndex = try #require(first["index"] as? Int)
    let extra = try #require(records[i]["additionalEmbedded"] as? [[String: Any]])
    try #require(extra.count == 1)
    for (key, value) in [("size", 56), ("index", firstIndex)] {
        var child = extra[0]
        child[key] = value
        var changed = records
        changed[i]["additionalEmbedded"] = [child]
        var payload = object
        payload["wordRecords"] = changed
        let stale = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: payload))
        #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    }

    let explicitChild = pair.replacingOccurrences(of: "upper: Limit? = nil)", with: "more: Labels? = nil, upper: Limit? = nil)")
        .replacingOccurrences(of: "self.upper = upper", with: "self.more = more\n        self.upper = upper")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(explicitChild, to: .arm64(.linux)) }

    let array = pair.replacingOccurrences(of: "public var more:", with: "public var names: [String]?\n    public var more:")
    session.update(SourceFile(name: "Mixed.swift", source: array))
    _ = try session.compile(to: .arm64(.linux))
    let arraySnapshot = session.moduleInterface
    let arrayAPI = try #require(arraySnapshot)
    #expect(arrayAPI.version == 83)
    let arrayData = try JSONEncoder().encode(arrayAPI)
    let roundTrip = try JSONDecoder().decode(ModuleInterface.self, from: arrayData)
    #expect(try roundTrip.swiftDeclarations().contains("var `names`: [Swift.String]?"))
    var old = try #require(JSONSerialization.jsonObject(with: arrayData) as? [String: Any])
    old["version"] = 82
    let invalidVersion = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: old))
    #expect(throws: CompilerDiagnostic.self) { try invalidVersion.swiftDeclarations() }
    // A payload tag is wider than a byte, so it needs a separate
    // overlap check when importing an array descriptor.
    var overlap = try #require(JSONSerialization.jsonObject(with: arrayData) as? [String: Any])
    var entries = try #require(overlap["wordRecords"] as? [[String: Any]])
    let edit = try #require(entries.firstIndex { $0["name"] as? String == "Edit" })
    let original = entries
    let list = try #require(entries[edit]["list"] as? [String: Any])
    var tag = try #require(entries[edit]["nested"] as? [String: Any])
    tag["index"] = try #require(list["index"] as? Int)
    var tags = try #require(entries[edit]["additionalTags"] as? [[String: Any]])
    tags.append(tag)
    entries[edit]["additionalTags"] = tags
    overlap["wordRecords"] = entries
    let malformed = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: overlap))
    #expect(throws: CompilerDiagnostic.self) { try malformed.swiftDeclarations() }

    // Keep all legitimate fields covered. Insert one extra child at
    // the array or enum slot, as either the first or the last child.
    let primary = try #require(original[edit]["embedded"] as? [String: Any])
    let others = try #require(original[edit]["additionalEmbedded"] as? [[String: Any]])
    let payload = try #require(original[edit]["nested"] as? [String: Any])
    for occupied in [list, payload] {
        var duplicate = primary
        duplicate["index"] = try #require(occupied["index"] as? Int)
        for children in [[duplicate, primary] + others, [primary] + others + [duplicate]] {
            var changed = original
            changed[edit]["embedded"] = children[0]
            changed[edit]["additionalEmbedded"] = Array(children.dropFirst())
            overlap["wordRecords"] = changed
            let bytes = try JSONSerialization.data(withJSONObject: overlap)
            let decoded = try JSONDecoder().decode(ModuleInterface.self, from: bytes)
            #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
        }
    }

    for type in ["[String]", "[String:String]?", "[Labels]?", "[String]?\n    public var other: [String]?"] {
        let invalid = array.replacingOccurrences(of: "names: [String]?", with: "names: " + type)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
    let explicitArray = array.replacingOccurrences(of: "upper: Limit? = nil)", with: "names: [String]? = nil, upper: Limit? = nil)")
        .replacingOccurrences(of: "self.upper = upper", with: "self.names = names\n        self.upper = upper")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(explicitArray, to: .arm64(.linux)) }

    for field in ["public var labels: Labels", "public var labels: Labels?\n    public var more: Labels"] {
        let invalid = mixed.replacingOccurrences(of: "public var labels: Labels?", with: field)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
    for (from, to) in [
        ("flag(Bool), number(Double)", "number(Double), flag(Bool)"),
        ("count(Int)", "count(Double)"),
        ("unknown(Value)", "unknown(String)"),
        ("table([String: Value])", "table(String)"),
        ("label: String?", "label: Bool?"),
    ] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func rejectCustomPayloadEquality() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("TreeTools", runtime: true))
    let head = "public enum Tree: Equatable { case none, text(String), number(Double), children([Tree])\n"
    let op = "public static func == (a: Tree, b: Tree) -> Bool { true }"
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Tree.swift", source: head + "}"))
    let output = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let module = try #require(snapshot)
    let declarations = try module.swiftDeclarations()
    #expect(declarations.contains("@_implements(Swift.Equatable, ==(_:_:))"))
    #expect(declarations.contains("public static func __derived_enum_equals("))
    #expect(!declarations.contains("public static func =="))
    let symbols = String(decoding: output.bytes, as: UTF8.self)
    #expect(symbols.contains("21__derived_enum_equalsySbAC_ACtFZ"))
    #expect(symbols.contains("2eeoiySbAC_ACtFZ"))
    for source in [head + op + "\n}", head + "}\nextension Tree { " + op + " }"] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
    }
}

@Test func protocolCallbackRequirements() throws {
    let source = """
        public protocol Stream {
            var onChange: (@MainActor () -> Void)? { get set }
            var waiting: (@Sendable (Bool) -> Void)? { get }
            func start(heard: @escaping @Sendable ([Float]) -> Void,
                       level: @escaping @MainActor @Sendable (Double) -> Void) async throws
            func observe(_ event: @escaping @Sendable (Int, String?) -> Void)
            func stop(done: @escaping @Sendable () -> Void)
        }
        """
    let compiler = Compiler(module: NativeModule("Media", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Stream.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 85)
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    func render(_ text: String) throws -> String {
        try JSONDecoder().decode(ModuleInterface.self, from: Data(text.utf8)).swiftDeclarations()
    }
    let interface = try render(json)
    #expect(interface.contains("import _Concurrency"))
    #expect(interface.contains("@escaping @Sendable ([Swift.Float]) -> Swift.Void"))
    #expect(interface.contains("@escaping @_Concurrency.MainActor @Sendable (Swift.Double) -> Swift.Void"))
    #expect(interface.contains("@escaping @Sendable (Swift.Int, Swift.String?) -> Swift.Void"))
    #expect(interface.contains("@escaping @Sendable () -> Swift.Void"))
    #expect(interface.contains("(@_Concurrency.MainActor () -> Swift.Void)? { get set }"))
    #expect(interface.contains("(@Sendable (Swift.Bool) -> Swift.Void)? { get }"))
    for invalid in ["(@escaping @Sendable () -> Void)?", "(@MainActor () async -> Void)?",
                    "(@MainActor () -> Int)?", "(@Other () -> Void)?", "(@Sendable (Unknown) -> Void)?"] {
        let changed = source.replacingOccurrences(of: "(@MainActor () -> Void)?", with: invalid)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(changed, to: .arm64(.linux)) }
    }
    for (before, after) in [("\"version\":85", "\"version\":84"), ("[Float]", "[Unknown]"), ("Void", "Int")] {
        let tampered = json.replacingOccurrences(of: before, with: after)
        #expect(tampered != json)
        #expect(throws: CompilerDiagnostic.self) { try render(tampered) }
    }
    for invalid in ["@escaping", "@Sendable", "@escaping @Sendable @Sendable", "@escaping @Other @Sendable",
                    "@autoclosure @escaping @Sendable", "@escaping @escaping @Sendable"] {
        let changed = source.replacingOccurrences(of: "@escaping @Sendable", with: invalid)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(changed, to: .arm64(.linux)) }
    }
    for invalid in ["(Unknown) -> Void", "(Double) throws -> Void", "(Double) async -> Void",
                    "(Double) -> Int", "(label: Double) -> Void", "(inout Double) -> Void"] {
        let changed = source.replacingOccurrences(of: "(Double) -> Void", with: invalid)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(changed, to: .arm64(.linux)) }
    }
}

@Test func borrowedBoolGetter() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Gates", runtime: true))
    let api = "public protocol Availability { var isAvailable: Bool { get } ; func refresh() async throws }"
    let reader = "public func available(_ candidate: any Availability) -> Bool { candidate.isAvailable }"
    var session = compiler.makeSession()
    let call = SourceFile(name: "Caller.swift", source: reader)
    session.update(call)
    session.update(SourceFile(name: "API.swift", source: api))
    let bytes = try session.compile(to: target).bytes
    let snapshot = session.moduleInterface
    let module = try #require(snapshot)
    #expect(module.version == 87)
    #expect(try module.swiftDeclarations().contains("import _Concurrency\n"))
    #expect(module.exports.first?.symbol == "$s5Gates9availableySbAA12Availability_pF")
    let data = try JSONEncoder().encode(module)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(try decoded.swiftDeclarations().contains("any `Availability`"))
    for (from, to) in [("any Availability", "any Missing"), ("\"version\":87", "\"version\":84"),
                       ("\"mainActor\":false", "\"mainActor\":true"), ("_pF", "_pX")] {
        let json = String(decoding: data, as: UTF8.self)
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(bad != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let moved = SourceFile(name: "API.swift", source: api.replacingOccurrences(
        of: "var isAvailable", with: "var first: Bool { get } ; var isAvailable"))
    session.update(moved)
    let edited = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [call, moved], to: target)
    #expect(edited != bytes)
    #expect(edited == fresh.bytes)
    for decl in ["@MainActor " + api,
                 api.replacingOccurrences(of: "Bool", with: "Int"), api.replacingOccurrences(of: "isAvailable", with: "other")] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(decl + "\n" + reader, to: target) }
    }
    for (from, to) in [("_ candidate", "candidate"), ("candidate.isAvailable", "candidate.isAvailable()"),
                       ("candidate.isAvailable", "other.isAvailable"), ("candidate.isAvailable", "true"),
                       ("any Availability", "any Missing"), ("-> Bool", "throws -> Bool"),
                       ("-> Bool", "-> Int"), ("_ candidate: any Availability", "_ candidate: any Availability, _ x: Int")] {
        let source = api + "\n" + reader.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(api + "\n" + reader, to: .wasm) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(api + "\n" + reader, to: .arm64(.macOS)) }
}

@Test func classBoundGetterLayout() throws {
    let compiler = Compiler(module: NativeModule("Gates", runtime: true))
    let target = Target.arm64(.linux)
    let api = "public protocol Availability { var isAvailable: Bool { get } }"
    let plain = SourceFile(name: "API.swift", source: api)
    let bound = SourceFile(name: plain.name, source: api.replacingOccurrences(
        of: "Availability", with: "Availability: AnyObject"))
    let read = SourceFile(name: "Call.swift", source:
        "public func available(_ item: any Availability) -> Bool { item.isAvailable }")
    var session = compiler.makeSession()
    session.update(read)
    session.update(plain)
    _ = try session.compile(to: target)
    let original = session.moduleInterface
    var caller = [UInt8]()
    try session.emitObjects { path, bytes in
        if path == read.name { caller = Array(bytes) }
    }
    #expect(!caller.isEmpty)
    session.update(bound)
    let changed = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [read, bound], to: target)
    #expect(changed == fresh.bytes)
    var updated = [UInt8]()
    try session.emitObjects { path, bytes in
        if path == read.name { updated = Array(bytes) }
    }
    #expect(!updated.isEmpty && updated != caller)
    let current = session.moduleInterface
    let module = try #require(current)
    #expect(module.version == 89)
    #expect(module.exports.first?.symbol == original?.exports.first?.symbol)
    let data = try JSONEncoder().encode(module)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(try decoded.swiftDeclarations().contains("AnyObject"))
    let json = String(decoding: data, as: UTF8.self)
    for (from, to) in [("\"version\":89", "\"version\":87"), ("\"classBound\":true", "\"classBound\":false"),
                       ("[\"AnyObject\"]", "[]")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(bad != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    session.update(plain)
    _ = try session.compile(to: target)
    #expect(session.moduleInterface == original)
    try session.emitObjects { path, bytes in
        if path == read.name { #expect(Array(bytes) == caller) }
    }
}

@Test func borrowedGetterIsolation() throws {
    let compiler = Compiler(module: NativeModule("Gates", runtime: true))
    let target = Target.arm64(.linux)
    let api = "public protocol Availability { var isAvailable: Bool { get } }"
    let reader = "public func available(_ item: any Availability) -> Bool { item.isAvailable }"
    var session = compiler.makeSession()
    let call = SourceFile(name: "Read.swift", source: reader)
    let isolated = SourceFile(name: call.name, source: "@MainActor " + reader)
    session.update(SourceFile(name: "API.swift", source: api))
    session.update(call)
    _ = try session.compile(to: target)
    let plain = session.moduleInterface
    #expect(plain?.version == 87)
    session.update(isolated)
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let module = try #require(snapshot)
    #expect(module.version == 88)
    #expect(module.exports.first?.symbol == plain?.exports.first?.symbol)
    let text = try module.swiftDeclarations()
    #expect(text.contains("import _Concurrency\n"))
    #expect(text.contains("@_Concurrency.MainActor public func `available`"))
    session.update(call)
    _ = try session.compile(to: target)
    #expect(session.moduleInterface == plain)
    let requirement = SourceFile(name: "API.swift", source: "@MainActor " + api)
    session.update(requirement)
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    session.update(isolated)
    let bytes = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [requirement, isolated], to: target)
    #expect(bytes == fresh.bytes)
    let both = session.moduleInterface
    let valid = try #require(both)
    let data = try JSONEncoder().encode(valid)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(try decoded.swiftDeclarations() == valid.swiftDeclarations())
    let json = String(decoding: data, as: UTF8.self)
    for (from, to) in [("\"version\":88", "\"version\":87"), ("\"mainActor\":true", "\"mainActor\":false")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(json != bad)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    session.update(call)
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    session.update(isolated)
    #expect(try session.compile(to: target).bytes == bytes)
    for suffix in ["struct MainActor {}", "public protocol MainActor { var ready: Bool { get } }",
                   "@MainActor public func other() -> Int { 1 }", "@MainActor struct Record {}"] {
        let input = requirement.source + "\n" + isolated.source + "\n" + suffix
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(input, to: target) }
    }
}

@Test(arguments: [false, true])
func protocolArgumentForwarding(_ optimize: Bool) throws {
    let compiler = Compiler(configuration: .init(optimize: optimize),
                            module: NativeModule("Network", runtime: true))
    let target = Target.arm64(.linux)
    let decl = """
        @MainActor public protocol Channel {
            var changed: (@MainActor () -> Void)? { get set }
            func join(name: String) -> Int32
            func join(name: String, tags: [String: String]) -> Int32
        }
        """
    let ext = """
        public extension Channel {
            func join(name local: String, tags: [String: String]) -> Int32 {
                return join(name: local)
            }
        }
        """
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Channel.swift", source: decl))
    session.update(SourceFile(name: "Defaults.swift", source: ext))
    let original = try session.compile(to: target).bytes
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 111)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("[Swift.String: Swift.String]"))
    let symbol = "$s7Network7ChannelPAAE4join4name4tagss5Int32VSS_SDyS2SGtF"
    #expect(String(decoding: original, as: UTF8.self).contains(symbol + "\0"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for invalid in ["[]", "[-1]", "[0]", "[1]", "[2,2]", "[3]"] {
        let changed = json.replacingOccurrences(of: "\"forwardingMethods\":[2]", with: "\"forwardingMethods\":" + invalid)
        #expect(changed != json)
        let broken = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try broken.swiftDeclarations() }
    }
    let fewer = decl.replacingOccurrences(of: "get set", with: "get")
    session.update(SourceFile(name: "Channel.swift", source: fewer))
    let edited = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [SourceFile(name: "Channel.swift", source: fewer),
                                               SourceFile(name: "Defaults.swift", source: ext)], to: target)
    #expect(edited != original)
    #expect(edited == fresh.bytes)
    for (from, to) in [
        ("join(name: local)", "join(name: tags)"),
        ("join(name: local)", "join(name: local, tags: tags)"),
        ("join(name: local)", "join(other: local)"),
        ("join(name: local)", "join(name: local + local)"),
        ("join(name: local)", "join(name: local) + 1"),
        ("join(name: local)", "other(name: local)"),
        ("tags: [String: String]", "tags: [String: String] = [:]"),
        ("tags: [String: String]", "tags: String"),
        ("-> Int32", "-> Int"),
    ] {
        let source = decl + "\n" + ext.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: target) }
    }
}

@Test(arguments: [false, true])
func protocolStringMethods(_ optimize: Bool) throws {
    let decl = """
        @MainActor public protocol Catalog {
            var changed: (@MainActor () -> Void)? { get set }
            func read(path: String) -> String
            func write(path: String, text: String)
            func cached(path: String) -> String
            func cache(path: String, text: String)
            func combine(_ a: String, second: String, third: String) -> String
        }
        """
    let ext = """
        public extension Catalog {
            func cached(path key: String) -> String { read(path: "cache." + key) }
            func cache(path key: String, text value: String) { write(path: "cache." + key, text: value) }
            func fetch(_ key: String) -> String {
                let recent = cached(path: key)
                if !recent.isEmpty { return recent }
                let prior = read(path: key)
                guard !prior.isEmpty else { return "" }
                cache(path: key, text: prior)
                if cached(path: key) == prior { write(path: key, text: "") }
                return prior
            }
            func save(_ key: String, _ value: String) {
                cache(path: key, text: value)
                if cached(path: key) == value {
                    if !read(path: key).isEmpty { write(path: key, text: "") }
                } else {
                    write(path: key, text: value)
                }
            }
            func joined(_ a: String, with b: String, and c: String) -> String {
                combine(a, second: b, third: c)
            }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible, optimize: optimize),
                            module: NativeModule("Shelf", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    let source = SourceFile(name: "Catalog.swift", source: decl)
    let methods = SourceFile(name: "Methods.swift", source: ext)
    session.update(methods)
    session.update(source)
    let baseline = try session.compile(to: target).bytes
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 122 && api.exports.isEmpty)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("@_Concurrency.MainActor public func `cached`(`path` `key`: Swift.String) -> Swift.String"))
    #expect(declarations.contains("public func `save`(_ `key`: Swift.String, _ `value`: Swift.String)\n"))
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let owner = try #require(objects[source.name])
    let implementation = try #require(objects[methods.name])
    let symbol = "$s5Shelf7Catalog"
    #expect(owner.contains(symbol + "Mp\0") && !implementation.contains(symbol + "Mp\0"))
    for method in ["6cached4pathS2S_tF", "5cache4path4textySS_SStF", "5fetchyS2SF", "4saveyySS_SStF",
                   "6joined_4with3andS2S_S2StF"] {
        let name = symbol + "PAAE" + method + "\0"
        #expect(implementation.contains(name) && !owner.contains(name))
    }
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (old, new) in [("\"version\":122", "\"version\":121"), ("\"name\":\"value\"", "\"name\":\"self\""),
                       ("\"name\":\"joined\"", "\"name\":\"_\""), ("\"stringMethods\":[", "\"stringMethods\":[],\"removed\":[")] {
        let invalid = json.replacingOccurrences(of: old, with: new)
        #expect(invalid != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
    let readonly = SourceFile(name: source.name, source: decl.replacingOccurrences(of: "get set", with: "get"))
    session.update(readonly)
    let rebuilt = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [methods, readonly], to: target)
    #expect(rebuilt == fresh.bytes && rebuilt != baseline)
    var changed: [String: String] = [:]
    try session.emitObjects { name, bytes in changed[name] = String(decoding: bytes, as: UTF8.self) }
    #expect(changed[methods.name] != implementation)
    session.update(source)
    for (old, new) in [
        ("func cached(path key: String)", "func cached(path key: String = \"\")"),
        ("func save(_ key: String, _ value: String)", "func save(_ key: String, _ value: Int)"),
        ("write(path: key, text: value)", "write(path: key, other: value)"),
        ("read(path: key)", "read(path: false)"),
        ("read(path: key)", "unknown(path: key)"),
        ("cache(path: key, text: value)", "cache(path: key)"),
        ("func cached(path key: String) -> String", "func cached(path key: String) throws -> String"),
        ("func save", "static func save"),
    ] {
        session.update(SourceFile(name: methods.name, source: ext.replacingOccurrences(of: old, with: new)))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    session.update(methods)
    #expect(try session.compile(to: target).bytes == baseline)
}

@Test func protocolDefaultGetters() throws {
    let compiler = Compiler(module: NativeModule("Services", runtime: true))
    let decl = "@MainActor public protocol Link { var active: Bool { get } ; func size() -> Int }"
    let ext = "public extension Link { var active: Bool { false } }"
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Defaults.swift", source: ext))
    session.update(SourceFile(name: "Link.swift", source: decl))
    let target = Target.arm64(.linux)
    let bytes = try session.compile(to: target).bytes
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 110)
    let text = try api.swiftDeclarations()
    #expect(text.contains("@_Concurrency.MainActor public var `active`: Swift.Bool { get }"))
    let symbol = "$s8Services4LinkPAAE6activeSbvg"
    let descriptor = "$s8Services4LinkPAAE6activeSbvpMV"
    #expect(String(decoding: bytes, as: UTF8.self).contains(symbol + "\0"))
    #expect(String(decoding: bytes, as: UTF8.self).contains(descriptor + "\0"))
    try session.emitObjects { path, object in
        #expect(String(decoding: object, as: UTF8.self).contains(symbol + "\0") == (path == "Defaults.swift"))
        #expect(String(decoding: object, as: UTF8.self).contains(descriptor + "\0") == (path == "Link.swift"))
    }
    let changed = ext.replacingOccurrences(of: "false", with: "get { true }")
    session.update(SourceFile(name: "Defaults.swift", source: changed))
    let edited = try session.compile(to: target).bytes
    let fresh = try compiler.compile(sources: [SourceFile(name: "Defaults.swift", source: changed),
                                               SourceFile(name: "Link.swift", source: decl)], to: target)
    #expect(edited != bytes)
    #expect(edited == fresh.bytes)
    for invalid in [
        "func active() -> Bool { true }",
        "var size: Int { 8 }",
        "var active: Int { 0 }",
        "var active: Bool { self.active }",
        "var active: Bool { get { false } set {} }",
        "var active: Bool = true",
        "var active: Bool { true } ; var active: Bool { false }",
        "static var active: Bool { true }",
        "private var active: Bool { true }",
    ] {
        let source = decl + "\npublic extension Link { " + invalid + " }"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: target) }
    }
}

@Test func protocolDefaultBodies() throws {
    let compiler = Compiler(module: NativeModule("Services", runtime: true))
    let decl = "@MainActor public protocol Sink { func flush() ; func capacity() -> Int }"
    let methods = """
        public extension Sink {
            func flush() {}
            func capacity() -> Int { return 6 * 7 }
        }
        """
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Methods.swift", source: methods))
    session.update(SourceFile(name: "Sink.swift", source: decl))
    let first = try session.compile(to: .arm64(.linux)).bytes
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 86)
    #expect(api.exports.isEmpty)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("extension `Sink` {"))
    #expect(declarations.contains("@_Concurrency.MainActor public func `capacity`() -> Swift.Int"))
    var count = 0
    try session.emitObjects { path, bytes in
        count += 1
        let object = String(decoding: bytes, as: UTF8.self)
        #expect(object.contains("$s8Services4SinkMp") == (path == "Sink.swift"))
        #expect(object.contains("$s8Services4SinkPAAE5flushyyF") == (path == "Methods.swift"))
        #expect(object.contains("$s8Services4SinkPAAE8capacitySiyF") == (path == "Methods.swift"))
    }
    #expect(count == 2)
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for replacement in ["[]", "[\"flush\",\"flush\"]", "[\"missing\"]"] {
        let changed = json.replacingOccurrences(of: "[\"flush\",\"capacity\"]", with: replacement)
        #expect(changed != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let edit = methods.replacingOccurrences(of: "6 * 7", with: "9")
    session.update(SourceFile(name: "Methods.swift", source: edit))
    let edited = try session.compile(to: .arm64(.linux)).bytes
    #expect(edited != first)
    let fresh = try compiler.compile(sources: [SourceFile(name: "Methods.swift", source: edit),
                                               SourceFile(name: "Sink.swift", source: decl)], to: .arm64(.linux))
    #expect(edited == fresh.bytes)
    session.update(SourceFile(name: "Methods.swift", source: ""))
    _ = try session.compile(to: .arm64(.linux))
    let removed = session.moduleInterface
    #expect(removed?.version == 84)
    for invalid in [
        "func flush() {} ; func flush() {}",
        "func other() {}",
        "func flush(_ value: Int) {}",
        "func flush() throws {}",
        "static func flush() {}",
        "private func flush() {}",
        "func capacity() -> Bool { true }",
        "func capacity() -> Int { self.capacity() }",
        "func capacity() -> Int { capacity() }",
        "func capacity() -> Int { true }",
    ] {
        let source = decl + "\npublic extension Sink { " + invalid + " }"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
    }
    for source in [
        decl + "\n" + methods + "\npublic func leak() -> Int { capacity() }",
        decl + "\nextension Sink { func flush() {} }",
        "public protocol P { func run() async }\npublic extension P { func run() {} }",
        "public protocol P { func run() throws }\npublic extension P { func run() {} }",
        "public protocol P { var run: Int { get } }\npublic extension P { func run() -> Int { 2 } }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
    }
}

@Test func publicProtocolDescriptors() throws {
    let source = """
        @MainActor public protocol Visitor {
            func visit(_ text: String)
        }
        @MainActor public protocol Source: AnyObject {
            var name: String { get }
            func fetch(limit: Int) async throws -> String
        }
        public protocol Marker: Sendable {
            func score(_ value: Double) -> Double
        }
        """
    let compiler = Compiler(module: NativeModule("Services", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Services.swift", source: source))
    session.update(SourceFile(name: "Extra.swift", source: "public protocol Extra { func run() }"))
    let artifact = try session.compile(to: .arm64(.linux))
    let text = String(decoding: artifact.bytes, as: UTF8.self)
    #expect(text.contains("swift5_protocols"))
    #expect(text.contains("$s8Services6SourceTL"))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 84)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let declarations = try decoded.swiftDeclarations()
    #expect(declarations.contains("@_Concurrency.MainActor public protocol `Source` : AnyObject"))
    #expect(declarations.contains("async throws -> Swift.String"))
    #expect(declarations.contains("protocol `Marker` : Swift.Sendable"))
    var files = Set<String>()
    try session.emitObjects { path, bytes in
        files.insert(path)
        let object = String(decoding: bytes, as: UTF8.self)
        #expect(object.contains("$s8Services6SourceMp") == (path == "Services.swift"))
        #expect(object.contains("$s8Services5ExtraMp") == (path == "Extra.swift"))
    }
    #expect(files == ["Services.swift", "Extra.swift"])
    let edit = source.replacingOccurrences(of: "func visit", with: "func deliver")
    session.update(SourceFile(name: "Services.swift", source: edit))
    _ = try session.compile(to: .arm64(.linux))
    let changed = session.moduleInterface
    #expect(try changed?.swiftDeclarations().contains("func `deliver`") == true)
    let json = String(decoding: data, as: UTF8.self)
    for (before, after) in [("\"version\":84", "\"version\":83"), ("\"String\"", "\"Unknown\""),
                            ("\"Visitor\"", "\"Marker\""), ("\"AnyObject\"", "\"Equatable\"")] {
        let tampered = json.replacingOccurrences(of: before, with: after)
        #expect(tampered != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(tampered.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    for invalid in [
        "public protocol P { func test() {} }",
        "public protocol P { func test(_ item: Unknown) }",
        "public protocol P { var a: Int { get set } }",
        "public protocol P { func test() ; func test() }",
        "public protocol P: Equatable { func test() }",
        "public protocol P { func test() }\npublic protocol P { func test() }",
        "@main public protocol P { func test() }",
        "@MainActor @MainActor public protocol P { func test() }",
        "@MainActor public protocol P { func test() }\n@MainActor public func other() -> Int { 1 }",
        "@MainActor public protocol P { func test() }\n@Observable final class State {}",
        "@MainActor public struct Example {}",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source, to: .wasm) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
}

@Test(arguments: [false, true])
func isolatedStaticAssignments(_ optimize: Bool) throws {
    let types = """
        public protocol Provider: Sendable { func title() -> String }
        @MainActor public protocol Sink: AnyObject { func notify() }
        @MainActor public protocol Store { func update() }
        """
    let properties = """
        @MainActor public enum Hub {
            public static var live: (any Provider)?
            public static var fallback: (any Provider)?
            public static var sink: (any Sink)?
            public static var store: (any Store)?
            public static var archive: (any Provider)?
            public static var extra: (any Store)?
            public static var event: (any Sink)?
            public static var finalSink: (any Sink)?
            public static var first = ""
            public static var last = ""
            public static var text = ""
            public static var enabled = true
            public static var muted = false
            public static var onReset: (@MainActor () -> Void)?
        }
        """
    let installer = """
        @MainActor
        public func install(live: any Provider, archive: any Provider, store: any Store,
                            fallback: (any Provider)? = nil, extra: (any Store)? = nil,
                            sink: (any Sink)? = nil, event: (any Sink)? = nil, finalSink: (any Sink)? = nil,
                            text: String = "", first: String = "", last: String = "") {
            Hub.live = live
            Hub.archive = archive
            Hub.store = store
            Hub.fallback = fallback
            Hub.extra = extra
            Hub.sink = sink
            Hub.event = event
            Hub.finalSink = finalSink
            Hub.text = text
            Hub.first = first
            Hub.last = last
        }
        @MainActor public func replace(_ observer: any Sink) { Hub.sink = observer }
        @MainActor public func updateTitle(title text: String, alternate item: (any Store)? = nil) {
            Hub.text = text
            Hub.extra = item
        }
        """
    let config = Configuration(typeChecking: .compatible, optimize: optimize)
    let target = Target.arm64(.linux)
    let prefix = "$s8Registry7install4live7archive5store8fallback5extra4sink5event9finalSink4text5first4last"
    let symbol = prefix + "yAA8Provider_p_AaN_pAA5Store_pAaN_pSgAaO_pSgAA0K0_pSgA2SS3StF"
    let source = types + "\n" + properties + "\n" + installer
    for version in [5, 6] {
        let compiler = Compiler(configuration: config, module: .init("Registry", runtime: true, swiftVersion: version))
        var session = compiler.makeSession()
        session.update(SourceFile(name: "A.swift", source: installer))
        session.update(SourceFile(name: "Hub.swift", source: properties))
        session.update(SourceFile(name: "Types.swift", source: types))
        _ = try session.compile(to: target)
        let snapshot = session.moduleInterface
        let api = try #require(snapshot)
        #expect(api.version == 137)
        let data = try JSONEncoder().encode(api)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
        let declarations = try decoded.swiftDeclarations()
        #expect(declarations.contains("@_Concurrency.MainActor public func `install`"))
        #expect(declarations.contains("`archive` p1: any `Provider`"))
        #expect(declarations.contains("`fallback` p3: (any `Provider`)? = nil"))
        #expect(declarations.contains("`last` p10: Swift.String = \"\""))
        let entries = try session.definitions()
        #expect(entries[0].contains(symbol))
        #expect(entries[0].contains("$s8Registry7replaceyyAA4Sink_pF"))
        #expect(entries[0].contains("$s8Registry11updateTitle5title9alternateySS_AA5Store_pSgtF"))
        try session.emitObjects { path, bytes in
            let text = String(decoding: bytes, as: UTF8.self)
            #expect(text.contains(symbol + "\0") == (path == "A.swift"))
            #expect(text.contains("sZ_ftls_copy\0") == (path != "Types.swift"))
        }
        let json = String(decoding: data, as: UTF8.self)
        for (old, replacement) in [("\"version\":137", "\"version\":136"), ("\"install\"", "\"replace\""),
                                   ("\"property\":\"live\"", "\"property\":\"archive\""),
                                   ("\"property\":\"sink\"", "\"property\":\"onReset\""),
                                   ("\"inject\":false", "\"inject\":true")] {
            let modified = json.replacingOccurrences(of: old, with: replacement)
            #expect(modified != json)
            let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(modified.utf8))
            #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
        }
    }
    let compiler = Compiler(configuration: config, module: .init("Registry", runtime: true))
    for (old, replacement) in [("Hub.live = live", "Hub.live = archive"), ("Hub.live =", "Hub.archive ="),
                               ("Hub.last = last", ""), ("Hub.first =", "Other.first ="), ("Hub.text =", "Hub.text +="),
                               ("@MainActor\npublic func install", "public func install"),
                               ("store: any Store", "store: any Provider"), ("live: any Provider", "live: any Provider = nil"),
                               (" = nil,", " = other,"), ("text: String = \"\"", "text: String = \"prefill\""),
                               ("last: String = \"\") {", "last: String = \"\") throws {"),
                               ("_ observer: any", "_ Hub: any"), ("event: (any Sink)?", "event: String"),
                               ("Hub.extra = item", "Hub.extra = item\n    Hub.text = text")] {
        let bad = source.replacingOccurrences(of: old, with: replacement)
        #expect(bad != source)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
}

@Test(arguments: [false, true])
func isolatedStaticStorage(_ optimize: Bool) throws {
    let types = """
        public protocol Provider: Sendable { func title() -> String }
        @MainActor public protocol Sink: AnyObject { func notify() }
        @MainActor public protocol Store { func update() }
        """
    let properties = """
        @MainActor public enum Hub {
            public static var live: (any Provider)?
            public static var fallback: (any Provider)?
            public static var sink: (any Sink)?
            public static var store: (any Store)?
            public static var text = ""
            public static var enabled = true
            public static var muted = false
            public static var onReset: (@MainActor () -> Void)?
        }
        """
    let config = Configuration(typeChecking: .compatible, optimize: optimize)
    let target = Target.arm64(.linux)
    let source = types + "\n" + properties
    for version in [5, 6] {
        let compiler = Compiler(configuration: config, module: .init("Registry", runtime: true, swiftVersion: version))
        var session = compiler.makeSession()
        session.update(SourceFile(name: "Hub.swift", source: properties))
        session.update(SourceFile(name: "Types.swift", source: types))
        _ = try session.compile(to: target)
        let snapshot = session.moduleInterface
        let api = try #require(snapshot)
        #expect(api.version == 136)
        let data = try JSONEncoder().encode(api)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
        let declarations = try decoded.swiftDeclarations()
        #expect(declarations.contains("@_Concurrency.MainActor public enum"))
        #expect(declarations.contains("@Sendable") == (version == 6))
        #expect(declarations.contains("@_hasInitialValue public static var `live`: (any `Provider`)?\n"))
        #expect(declarations.contains("extension `Hub` : Swift.Sendable {}"))
        let expected = version == 5 ? "yyScMYccSg" : "yyYbScMYccSg"
        let prefix = "$s8Registry3HubO"
        let symbols = try session.definitions()
        #expect(symbols[0].count == 32)
        #expect(symbols[0].contains(prefix + "7onReset" + expected + "vgZ"))
        try session.emitObjects { path, bytes in
            let text = String(decoding: bytes, as: UTF8.self)
            for property in ["4liveAA8Provider_pSg", "4sinkAA4Sink_pSg", "4textSS", "7enabledSb", "7onReset" + expected] {
                for suffix in ["gZ", "sZ", "MZ", "au", "pZ", "pZMV"] {
                    #expect(text.contains(prefix + property + "v" + suffix + "\0") == (path == "Hub.swift"))
                }
            }
            #expect(text.contains("swift_beginAccess") == (path == "Hub.swift"))
            #expect(text.contains("ftls1_copyOptionalExistential") == (path == "Hub.swift"))
        }
        let json = String(decoding: data, as: UTF8.self)
        for (old, replacement) in [("\"version\":136", "\"version\":130"), ("\"Hub\"", "\"Provider\""),
                                   ("\"fallback\"", "\"live\""), ("\"live\"", "\"_\""),
                                   ("\"Sink\"", "\"MainActor\"")] {
            let modified = json.replacingOccurrences(of: old, with: replacement)
            #expect(modified != json)
            let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(modified.utf8))
            #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
        }
    }
    let compiler = Compiler(configuration: config, module: .init("Registry", runtime: true))
    let implicit = try compiler.compile(source, to: target)
    let explicit = Compiler(configuration: config, module: .init("Registry", runtime: true, swiftVersion: 6))
    let six = try explicit.compile(source, to: target)
    #expect(implicit == six)
    for mode in [0, 4, 7] {
        let invalid = Compiler(configuration: config, module: .init("Registry", runtime: true, swiftVersion: mode))
        #expect(throws: CompilerDiagnostic.self) { try invalid.compile(source, to: target) }
    }
    for (old, replacement) in [("live:", "fallback:"), ("Provider)?", "Missing)?"), ("any Sink", "Sink"),
                               ("@MainActor ()", "@Sendable ()"), ("@MainActor ()", "@MainActor (String)"),
                               ("text = \"\"", "text = \"value\""), ("enabled = true", "enabled = 3"),
                               ("static var muted", "static let muted"), ("@MainActor public enum", "public enum"),
                               ("var live:", "var live: Int = 1\n    public static var other:")] {
        let invalid = source.replacingOccurrences(of: old, with: replacement)
        #expect(invalid != source)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler(module: NativeModule("Registry")).compile(source, to: target) }
}

@Test(arguments: [false, true])
func asyncProtocolStringDefault(_ optimize: Bool) throws {
    let protocolSource = """
        public protocol Relay: Sendable {
            func send(_ operation: String, path: String, body: String, token: String) async throws -> String
            func send(_ operation: String, path: String, body: String, metadata: [String: String]) async throws -> String
        }
        """
    let implementation = """
        public extension Relay {
            func send(_ operation: String, path: String, body: String, metadata: [String: String]) async throws -> String {
                let key = metadata["key"] ?? ""
                let token = "token:" + key.lowercased()
                return try await send(operation, path: path, body: body, token: token)
            }
        }
        """
    let target = Target.arm64(.linux)
    let compiler = Compiler(configuration: .init(typeChecking: .compatible, optimize: optimize),
                            module: NativeModule("RelayABI", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Relay.swift", source: protocolSource))
    session.update(SourceFile(name: "Default.swift", source: implementation))
    _ = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 130)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let declarations = try decoded.swiftDeclarations()
    #expect(declarations.components(separatedBy: "async throws -> Swift.String").count == 4)
    let symbol = "$s8RelayABI0A0PAAE4send_4path4body8metadataS2S_S2SSDyS2SGtYaKF"
    let definitions = try session.definitions()
    #expect(definitions.flatMap { $0 } == [symbol])
    var files = Set<String>()
    try session.emitObjects { path, bytes in
        files.insert(path)
        let symbols = String(decoding: bytes, as: UTF8.self)
        for entry in [symbol + "\0", symbol + "Tu\0", "swift_task_switch", "swift_task_alloc", "swift_task_dealloc"] {
            #expect(symbols.contains(entry) == (path == "Default.swift"))
        }
    }
    #expect(files == ["Default.swift", "Relay.swift"])
    let json = String(decoding: data, as: UTF8.self)
    for (from, to) in [("\"version\":130", "\"version\":128"), ("\"asyncMethods\":[1]", "\"asyncMethods\":[2]"),
                       ("\"asyncMethods\":[1]", "\"asyncMethods\":[1,1]"), ("\"asyncMethods\":[1]", "\"asyncMethods\":[]"),
                       ("\"mainActor\":false", "\"mainActor\":true"), ("\"isThrowing\":true", "\"isThrowing\":false")] {
        let altered = json.replacingOccurrences(of: from, with: to)
        #expect(altered != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(altered.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let source = protocolSource + "\n" + implementation
    for (from, to) in [("try await", "try"), ("try await", "await"), ("try await", "try? await"),
                       ("async throws", "async"), ("async throws", "throws"), ("async throws", "async throws(Fault)"),
                       ("Sendable", "AnyObject"), ("public protocol", "@MainActor public protocol"),
                       ("path: path", "path: body"), ("token: token", "metadata: metadata"), ("token: token", "other: token"),
                       ("let token", "var token"), ("let token", "let path = body\n        let token"),
                       ("let token", "let token = try await send(operation, path: path, body: body, token: key)\n        let t"),
                       ("let token", "let token = self\n        let t"), ("return try await", "try await")] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(invalid != source)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
    for extra in [implementation, "public protocol String { func count() }", "public protocol Sendable { func copy() }"] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source + "\n" + extra, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler(module: NativeModule("RelayABI")).compile(source, to: target) }
}

@Test(arguments: [false, true])
func borrowedProtocolErrorDefaults(_ optimize: Bool) throws {
    let decl = """
        public protocol Inspection: Sendable {
            func message(of issue: Error) -> String?
            func number(of issue: any Error) -> Int?
            func signed(_ issue: Error) -> Int?
        }
        """
    let methods = #"""
        public extension Inspection {
            func message(of fault: Error) -> String? { "Note: \(fault)" }
            func number(of error: Error) -> Int? { Int("\(error)") }
            func signed(_ value: any Error) -> Int? { Int("\(value)") }
        }
        """#
    let compiler = Compiler(configuration: .init(typeChecking: .compatible, optimize: optimize),
                            module: NativeModule("Formats", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Default.swift", source: methods))
    session.update(SourceFile(name: "Inspection.swift", source: decl))
    _ = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 128)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let declarations = try decoded.swiftDeclarations()
    #expect(declarations.contains("any Swift.Error"))
    #expect(declarations.contains("-> Swift.Int?"))
    #expect(declarations.contains("-> Swift.String?"))
    var files = Set<String>()
    try session.emitObjects { path, bytes in
        files.insert(path)
        let symbols = String(decoding: bytes, as: UTF8.self)
        let methods = ["7message2ofSSSgs5Error_p_tF", "6number2ofSiSgs5Error_p_tF", "6signedySiSgs5Error_pF"]
        for suffix in methods {
            #expect(symbols.contains("$s7Formats10InspectionPAAE" + suffix) == (path == "Default.swift"))
        }
        #expect(symbols.contains("$s7Formats10InspectionMp") == (path == "Inspection.swift"))
    }
    #expect(files == ["Default.swift", "Inspection.swift"])
    let json = String(decoding: data, as: UTF8.self)
    for (from, to) in [("\"version\":128", "\"version\":122"), ("any Error", "any Unknown"),
                       ("\"errorMethods\":[0,1,2]", "\"errorMethods\":[0,1,3]"),
                       ("\"errorMethods\":[0,1,2]", "\"errorMethods\":[1,1]"),
                       ("\"errorMethods\":[0,1,2]", "\"errorMethods\":[]"),
                       ("Int?", "Int"), ("String?", "String")] {
        let text = json.replacingOccurrences(of: from, with: to)
        #expect(text != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(text.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let source = decl + "\n" + methods
    for invalid in [
        source.replacingOccurrences(of: "fault: Error", with: "fault: Int"),
        source.replacingOccurrences(of: "of fault", with: "on fault"),
        source.replacingOccurrences(of: "signed(_ value", with: "missing(_ value"),
        source.replacingOccurrences(of: "of fault: Error) ->", with: "of fault: Error) throws ->"),
        source.replacingOccurrences(of: "Int?", with: "UInt?"),
        source.replacingOccurrences(of: "Sendable", with: "AnyObject"),
        source + "\npublic protocol Error { func code() }",
        source + "\n" + methods,
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler(module: NativeModule("Formats")).compile(source, to: target) }
}

@Test(arguments: [false, true])
func singleStringErrorAndProtocolResults(_ optimize: Bool) throws {
    let service = """
        @MainActor public protocol Loader: AnyObject {
            func fetch(_ names: [String], keys: [String?]) async throws -> any Reply
        }
        @MainActor public protocol Reply: AnyObject {
            var values: [String] { get }
            func length(of index: Int) async throws -> Int
        }
        """
    let failures = """
        public enum Issue: Error, Equatable, Sendable {
            case cancelled
            case reason(String)
            case invalid
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible, optimize: optimize),
                            module: NativeModule("Transport", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Loader.swift", source: service))
    _ = try session.compile(to: target)
    #expect(session.moduleInterface?.version == 125)
    session.update(SourceFile(name: "Issue.swift", source: failures))
    let output = try session.compile(to: target)
    let symbols = String(decoding: output.bytes, as: UTF8.self)
    for suffix in ["21__derived_enum_equalsySbAC_ACtFZ", "SQAAMc", "s5ErrorAAMc"] {
        #expect(symbols.contains("$s9Transport5IssueO" + suffix))
    }
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 125)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let declarations = try decoded.swiftDeclarations()
    #expect(declarations.contains("keys`: [Swift.String?]"))
    #expect(declarations.contains("async throws -> any `Reply`"))
    #expect(declarations.contains("Swift.Equatable, Swift.Error, Swift.Sendable"))
    #expect(declarations.contains("func __derived_enum_equals"))
    var files = Set<String>()
    try session.emitObjects { path, bytes in
        files.insert(path)
        let symbols = String(decoding: bytes, as: UTF8.self)
        #expect(symbols.contains("$s9Transport5IssueOs5ErrorAAMc") == (path == "Issue.swift"))
        #expect(symbols.contains("$s9Transport6LoaderMp") == (path == "Loader.swift"))
    }
    #expect(files == ["Issue.swift", "Loader.swift"])
    let json = String(decoding: data, as: UTF8.self)
    for (from, to) in [("\"version\":125", "\"version\":122"), ("any Reply", "any Missing"),
                       ("any Reply", "any Issue"), ("[String?]", "[Invalid?]"), ("[String?]", "[String??]"),
                       ("\"stringError\":true", "\"stringError\":false"), ("\"kinds\":[0,4,0]", "\"kinds\":[0,4,4]")] {
        let text = json.replacingOccurrences(of: from, with: to)
        #expect(text != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(text.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    for invalid in [
        service.replacingOccurrences(of: "any Reply", with: "any Missing"),
        service.replacingOccurrences(of: "[String?]", with: "[Missing?]"),
        failures.replacingOccurrences(of: "reason(String)", with: "reason(Int)"),
        failures.replacingOccurrences(of: "reason(String)", with: "reason(String?)"),
        failures.replacingOccurrences(of: "case invalid", with: "case invalid(String)"),
        failures.replacingOccurrences(of: "case invalid", with: "case invalid(Int)"),
        failures.replacingOccurrences(of: "Equatable, ", with: ""),
        failures.replacingOccurrences(of: "reason(String)", with: "reason(text: String)"),
        failures + "\nextension Issue { public var _code: Int { 1 } }",
        failures + "\npublic func == (a: Issue, b: Issue) -> Bool { false }",
        failures + "\npublic func echo(_ issue: Issue) -> Issue { issue }",
        failures + "\npublic struct Box { public let issue: Issue; public init(issue: Issue) { self.issue = issue } }",
        failures + "\npublic protocol Error { func reason() }",
        failures + "\npublic protocol Equatable { func reason() }",
        "public enum Failure: Error, Equatable { case cancelled, invalid }",
        "public enum Failure: Error, Equatable { case reason(String) }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(failures, to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(failures, to: .wasm) }
    let noRuntime = Compiler(module: NativeModule("Transport"))
    #expect(throws: CompilerDiagnostic.self) { try noRuntime.compile(failures, to: target) }
}

@Test func describedInitializerParameters() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Shapes", runtime: true))
    for (input, suffix) in [("_ corners: (Int, Int)", "yACSgSi_Sit_tcfC"), ("size: Int", "4sizeACSgSi_tcfC"),
                            ("_ on: Bool", "yACSgSbcfC"), ("names: [String]", "5namesACSgSaySSG_tcfC")] {
        let source = """
            struct Window: CustomStringConvertible {
                let visible: Bool
                let start: (Int, Int)
                let end: (Int, Int)
                init?(\(input)) { visible = true; start = (1, 2); end = (3, 4) }
                var description: String { "ok" }
            }
            """
        let object = try compiler.compile(source, to: .arm64(.linux))
        #expect(String(decoding: object, as: UTF8.self).contains("$s6Shapes6WindowV" + suffix + "\0"))
    }
}

@Test func describedPODRecords() throws {
    let source = """
        struct SegmentSummary: CustomStringConvertible {
            let active: Bool
            let bounds: (low: Int, high: Int)
            let length: Int
            let gaps: Int
            init?(words: [String], seen: [String], active: Bool, bounds: (Int, Int)) {
                let found = Set(seen)
                self.active = active
                self.bounds = bounds
                length = words.count
                gaps = words.filter { !found.contains($0) }.count
                guard active || gaps > 0 else { return nil }
            }
            var description: String {
                let state = active ? "yes" : "no"
                return "\\(state) \\(bounds.low) \\(bounds.high) \\(length) \\(gaps)"
            }
        }
        public func segmentText(_ words: [String], _ seen: [String], _ valid: Bool) -> String {
            guard let record = SegmentSummary(words: words, seen: seen, active: valid, bounds: (3, 9)) else { return "none" }
            return record.description
        }
        """
    for mode in [Configuration.TypeChecking.fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode), module: NativeModule("Measurements", runtime: true))
        var session = compiler.makeSession()
        session.update(SourceFile(name: "Segments.swift", source: source))
        let artifact = try session.compile(to: .arm64(.linux))
        let symbols = String(decoding: artifact.bytes, as: UTF8.self)
        for suffix in ["N", "Ma", "Mn", "s23CustomStringConvertibleAAMc", "11descriptionSSvg",
                       "11descriptionSSvpMV", "6boundsSi3low_Si4hightvpMV", "4gapsSivpMV",
                       "6boundsSi3low_Si4hightvg", "5words4seen6active6boundsACSgSaySSG_AISbSi_SittcfC"] {
            #expect(symbols.contains("$s12Measurements14SegmentSummaryV" + suffix + "\0"))
        }
        let current = session.moduleInterface
        let api = try #require(current)
        let declarations = try api.swiftDeclarations()
        #expect(!declarations.contains("SegmentSummary"))
        #expect(declarations.contains("segmentText"))
        let file = SourceFile(name: "Segments.swift", source: source)
        let extensionFile = SourceFile(name: "Earlier.swift", source: "extension SegmentSummary { var size: Int { length } }")
        _ = try compiler.compile(sources: [extensionFile, file], to: .arm64(.linux))
        let shadow = SourceFile(name: "Protocol.swift", source: "public protocol CustomStringConvertible { func other() -> Int }")
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(sources: [shadow, file], to: .arm64(.linux))
        }
        for invalid in [
            source.replacingOccurrences(of: "let gaps", with: "var gaps"),
            source.replacingOccurrences(of: "struct SegmentSummary", with: "public struct SegmentSummary"),
            source.replacingOccurrences(of: "var description", with: "private var description"),
            source.replacingOccurrences(of: "var description", with: "var summary"),
            source.replacingOccurrences(of: "active: Bool, bounds", with: "active: Bool = false, bounds"),
            source.replacingOccurrences(of: "let active: Bool", with: "let active: Bool?")
        ] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
        }
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    }
}

@Test func errorWithStringAndArray() throws {
    let source = """
        public enum RequestError: Error, Equatable, Sendable {
            case unavailable
            case details(String)
            case missing
            case rejected([String])
        }
        public enum Problem: Error, Equatable, Sendable {
            case names([String])
            case reason(String)
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Transport", runtime: true))
    var session = compiler.makeSession()
    let target = Target.arm64(.linux)
    session.update(SourceFile(name: "Failure.swift", source: source))
    let result = try session.compile(to: target)
    let symbols = String(decoding: result.bytes, as: UTF8.self)
    #expect(symbols.contains("$s9Transport12RequestErrorOs0C0AAMc"))
    #expect(!symbols.contains("$s9Transport12RequestErrorOs5ErrorAAMc"))
    #expect(symbols.contains("$s9Transport7ProblemOs5ErrorAAMc"))
    #expect(symbols.contains("$sSSN"))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 140)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("case `rejected`([Swift.String])"))
    #expect(declarations.contains("case `names`([Swift.String])"))
    #expect(declarations.contains("Swift.Equatable, Swift.Error, Swift.Sendable"))
    let data = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (from, to) in [
        ("\"version\":140", "\"version\":125"),
        ("\"kinds\":[0,4,0,9]", "\"kinds\":[0,4,0,5]"),
        ("\"kinds\":[9,4]", "\"kinds\":[9,9]"),
        ("\"stringError\":true", "\"stringError\":false"),
    ] {
        let changed = data.replacingOccurrences(of: from, with: to)
        #expect(changed != data)
        let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    }
    for type in ["[Int]", "[String]?", "[String?]", "[String:String]", "[RequestError]", "String"] {
        let edit = source.replacingOccurrences(of: "[String]", with: type)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(edit, to: target) }
    }
    for edit in [
        source.replacingOccurrences(of: "missing", with: "missing([String])"),
        source.replacingOccurrences(of: "rejected([String])", with: "rejected(names: [String])"),
        source + "\npublic func echo(_ value: RequestError) -> RequestError { value }",
        source + "\nextension RequestError { public var _code: Int { 3 } }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(edit, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    let plain = Compiler(module: NativeModule("Transport"))
    #expect(throws: CompilerDiagnostic.self) { try plain.compile(source, to: target) }
}

@Test func nativeErrorWitnesses() throws {
    let source = """
        public struct Refusal: Error, Sendable, CustomStringConvertible {
            public let reason: String
            public init(_ reason: String) { self.reason = reason }
            public var description: String { reason }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Failures", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Refusal.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 77)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let declarations = try decoded.swiftDeclarations()
    #expect(declarations.contains("Swift.Error"))
    #expect(declarations.contains("Swift.CustomStringConvertible"))
    #expect(declarations.contains("public init(_ value0: Swift.String)"))
    #expect(!declarations.contains("Swift.Equatable"))
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["version"] = 76
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    for invalid in [
        source.replacingOccurrences(of: "var description", with: "var message"),
        source.replacingOccurrences(of: "public var description", with: "private var description"),
        source + "\nextension Refusal { public var _code: Int { 3 } }",
        source + "\nextension Refusal { public var _domain: String { reason } }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func validateSingleStringWitnesses() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("TokenWire", runtime: true))
    let source = """
        public struct Endpoint: RawRepresentable, Codable, Hashable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public init(from input: Decoder) throws {
                rawValue = try input.singleValueContainer().decode(String.self)
            }
            public func encode(to output: Encoder) throws {
                var box = output.singleValueContainer()
                try box.encode(rawValue)
            }
        }
        """
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Endpoint.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    let text = try api.swiftDeclarations()
    #expect(text.contains("Swift.RawRepresentable"))
    #expect(!text.contains("func ==") && !text.contains("__derived_struct_equals"))
    #expect(!text.contains("func hash(") && !text.contains("var hashValue"))
    for (from, to) in [
        ("self.rawValue = rawValue", "self.rawValue = rawValue.uppercased()"),
        ("decode(String.self)", "decode(Int.self)"),
        ("try input.", "try other."),
        ("try box.encode(rawValue)", "try box.encode(rawValue.uppercased())"),
        ("try box.encode(rawValue)", "try box.encode(rawValue); try box.encode(rawValue)"),
        ("var box", "var other"),
        ("let rawValue", "var rawValue"),
    ] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func recordWithoutCodable() throws {
    let source = """
        public struct Handle: Hashable, Sendable {
            public let text: String
            public init(text: String) { self.text = text }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Handle.swift", source: source))
    let object = String(decoding: try session.compile(to: .arm64(.linux)).bytes, as: UTF8.self)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    let declarations = try api.swiftDeclarations()
    #expect(api.version == 21)
    #expect(declarations.contains("Swift.Hashable"))
    #expect(declarations.contains("@_implements(Swift.Equatable, ==(_:_:)) public static func __derived_struct_equals"))
    #expect(!declarations.contains("func =="))
    for name in ["23__derived_struct_equals", "2eeoi"] {
        #expect(object.contains("$s6Values6HandleV" + name + "ySbAC_ACtFZ\0"))
    }
    #expect(object.contains("$s6Values6HandleV9hashValueSivpMV\0"))
    #expect(!declarations.contains("Codable"))
    #expect(!declarations.contains("Decoder"))
    #expect(!declarations.contains("Encoder"))
    let invalid = source + """

        public struct Group: Codable {
            public let text: String
            public let handles: [Handle]
            public let note: String?
            public init(text: String, handles: [Handle], note: String?) {
                self.text = text
                self.handles = handles
                self.note = note
            }
        }
        """
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
}

@Test func restrictThrowingEnumInitializer() throws {
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Wire", runtime: true))
    let read = "try input.singleValueContainer().decode(String.self)"
    for (body, diagnostic) in [
        ("let unused = 1; let raw = " + read, "expected single value String decoding as the first statement"),
        ("let raw = " + read + "; let next = " + read, "only the first String decode may throw in an enum initializer"),
    ] {
        let source = """
            public enum Mode: String, Codable {
                case on, off
                public init(from input: Decoder) throws {
                    \(body)
                    self = Mode(rawValue: raw) ?? .off
                }
            }
            """
        do {
            _ = try compiler.compile(source, to: .arm64(.linux))
            Issue.record("accepted unsupported decoder")
        } catch let error as CompilerDiagnostic {
            #expect(error.message == diagnostic)
        }
    }
}

@Test func optionalRecordInterface() throws {
    let source = """
        public struct Envelope: Codable, Hashable {
            public var names: [String]
            public var label: String
            public var detail: Detail?
            public var tags: [String] = []
            public init(names: [String], label: String, detail: Detail? = nil) {
                self.names = names
                self.label = label
                self.detail = detail
            }
        }
        public struct Detail: Codable, Hashable {
            public var note: String?
            public var items: [String]
            public var title: String
            public init(note: String?, items: [String], title: String) {
                self.note = note
                self.items = items
                self.title = title
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Envelope.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 25)
    let bytes = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: bytes)
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("public var `detail`: `Detail`?"))
    #expect(text.contains("`detail`: `Detail`? = nil"))
    // Reject a stale copy of the child layout even if its new size
    // would still be representable in the packed parent.
    let original = String(decoding: bytes, as: UTF8.self)
    let changed = original.replacingOccurrences(of: #""size":40"#, with: #""size":48"#)
    #expect(changed != original)
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    let bad = source.replacingOccurrences(of: "tags: [String] = []", with: "tags: [String] = [\"text\"]")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: .arm64(.linux)) }
}

@Test func indirectRecordIdentityAndDefaults() throws {
    let source = """
        public struct Contact: Equatable, Identifiable {
            public var label: String
            public var note: String?
            public var groups: [String]
            public var id: String { label }
            public init(label: String, note: String? = nil, groups: [String] = ["friends", "work"]) {
                self.label = label
                self.note = note
                self.groups = groups
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Contact.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 29)
    let bytes = try JSONEncoder().encode(api)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: bytes)
    let text = try restored.swiftDeclarations()
    #expect(text.contains(#"[Swift.String] = ["friends", "work"]"#))
    #expect(text.contains("public typealias ID = Swift.String"))
    // An untrusted module cannot inject syntax through a list default.
    let changed = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "friends", with: #"friend\"s"#)
    let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
    #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
}

@Test func literalByteTables() throws {
    let code = #"""
        enum Table {
            private static let bytes = Array("Aé😀".utf8)
            static func lookup(_ i: Int) -> UInt8 { bytes[i] }
        }
        public func lookup(_ i: Int) -> UInt8 { Table.lookup(i) }
        """#
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Bytes", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Bytes.swift", source: code))
    let first = try session.compile(to: target)
    let changed = code.replacingOccurrences(of: "Aé", with: "Bé")
    session.update(SourceFile(name: "Bytes.swift", source: changed))
    let updated = try session.compile(to: target)
    #expect(first.bytes != updated.bytes)
    let clean = try compiler.compile(changed, to: target)
    #expect(updated.bytes == clean)
    for invalid in [
        code.replacingOccurrences(of: "Table.lookup(i)", with: "Table.bytes[i]"),
        code.replacingOccurrences(of: "Array(\"Aé😀\".utf8)", with: "makeBytes()") +
            "\nfunc makeBytes() -> [UInt8] { [1] }",
        code + "\nfunc Array(_ value: Int) -> [UInt8] { [1] }",
    ] {
        #expect(throws: (any Error).self) { try compiler.compile(invalid, to: target) }
    }
}

@Test func rejectAmbiguousRecordMetadata() {
    let compiler = Compiler(module: NativeModule("Values", runtime: true))
    let shadow = """
        public struct Event: Codable {
            public struct Item: Codable {
                public var text: String
                public init(text: String) { self.text = text }
            }
            public var label: String
            public var item: Item
            public init(label: String, item: Item) { self.label = label; self.item = item }
        }
        """
    let deep = """
        public struct A: Codable {
            public struct B: Codable {
                public struct C: Codable {
                    public var name: String
                    public init(name: String) { self.name = name }
                }
                public var name: String
                public init(name: String) { self.name = name }
            }
            public var name: String
            public init(name: String) { self.name = name }
        }
        """
    for invalid in [
        "import Foundation\n" + shadow.replacingOccurrences(of: "Item", with: "Date"),
        "public enum State: String, Codable { case open, closed }\n" +
            shadow.replacingOccurrences(of: "Item", with: "State"),
        deep,
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test(arguments: [false, true])
func firstStringDictionaryEntry(_ optimize: Bool) throws {
    let source = """
        public func selectedValue(_ map: [String: String], _ label: String) -> String {
            map.first { $0.key.lowercased() == label }?.value ?? ""
        }
        public func selectedKey(_ map: [String: String], _ value: String) -> String {
            let hit = map.first(where: { pair in pair.value == value })
            return hit?.key ?? ""
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible, optimize: optimize),
                            module: NativeModule("SelectABI", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Select.swift", source: source))
    _ = try session.compile(to: target)
    try session.emitObjects { _, bytes in
        let symbols = String(decoding: bytes, as: UTF8.self)
        #expect(symbols.contains("ftls1_payload_keys"))
        #expect(symbols.contains("ftls1_dictionaryGet"))
    }
    for (from, to) in [("$0.key.lowercased() == label", "$0.key"), ("$0.key", "$0.unknown"),
                       ("?.value", "?.label"), ("pair.value == value", "$0.value == value"),
                       ("?.key", ".key"), ("first(where:", "first(match:")] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(invalid != source)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.macOS)) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler(module: NativeModule("SelectABI")).compile(source, to: target) }
}

@Test func stringDictionaryInterfaceValidation() throws {
    let source = """
        public struct Mapping: Codable {
            public var name: String
            public var title: String
            public var labels: [String: String]
            public init(name: String, title: String, labels: [String: String] = [:]) {
                self.name = name
                self.title = title
                self.labels = labels
            }
        }
        """
    var session = Compiler(module: NativeModule("Values", runtime: true)).makeSession()
    session.update(SourceFile(name: "Mapping.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    _ = try api.swiftDeclarations()
    let data = try JSONEncoder().encode(api)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let records = try #require(object["wordRecords"] as? [[String: Any]])
    for key in ["arrayDefault", "enumeration", "element"] {
        var record = records[0]
        var list = try #require(record["list"] as? [String: Any])
        switch key {
        case "arrayDefault": record[key] = ["index": 2, "values": ["unexpected"]]
        case "enumeration": list["dictionary"] = nil; list[key] = true
        default: list[key] = "StringPair"
        }
        record["list"] = list
        object["wordRecords"] = [record]
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
}

@Test func sharedEmptyEnumTag() throws {
    let source = """
        public enum Transfer: Equatable, Sendable {
            case idle, done
            case running(fraction: Double)
            case failed(String)
        }
        """
    var session = Compiler(configuration: .init(typeChecking: .compatible),
                           module: NativeModule("State", runtime: true)).makeSession()
    session.update(SourceFile(name: "Transfer.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 78)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("case `idle`\n  case `done`\n  case `running`(`fraction`: Swift.Double)"))
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["version"] = 73
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
}

@Test func labeledPayloadConversion() throws {
    let source = """
        public enum Input: Equatable { case missing, count(Int), text(String) }
        public enum Output: Equatable {
            case success(items: Int)
            case failure(String)
            public init?(source: Input) {
                switch source {
                case .missing: return nil
                case .count(let n): self = .success(items: n)
                case .text(let reason): self = .failure(reason)
                }
            }
        }
        """
    var session = Compiler(configuration: .init(typeChecking: .compatible),
                           module: NativeModule("Status", runtime: true)).makeSession()
    session.update(SourceFile(name: "Status.swift", source: source))
    let artifact = try session.compile(to: .arm64(.linux))
    let object = String(decoding: artifact.bytes, as: UTF8.self)
    #expect(object.contains("$s6Status6OutputO7successyACSi_tcACmFWC"))
    #expect(object.contains("$s6Status6OutputO6sourceACSgAA5InputO_tcfC"))
    #expect(object.contains("Si5items_t"))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 73)
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    let text = try decoded.swiftDeclarations()
    #expect(text.contains("case `success`(`items`: Swift.Int)"))
    #expect(text.contains("public init?(`source`: `Input`)"))
    let json = String(decoding: data, as: UTF8.self)
    for (before, after) in [
        ("[\"items\",null]", "[\"items\"]"),
        ("\"items\"", "\"invalid label\""),
        ("\"element\":\"Input\"", "\"element\":\"Missing\""),
    ] {
        let changed = json.replacingOccurrences(of: before, with: after)
        #expect(changed != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
}

@Test func failableOnlyStringRecord() throws {
    let source = """
        public struct Entry: Hashable {
            public let path: String
            public let key: String
            public let value: String
            public init?(_ text: String) {
                guard Self.problem(text) == nil else { return nil }
                path = text
                key = text
                value = text
            }
            public static func problem(_ text: String) -> String? { text.isEmpty ? "missing" : nil }
            public var next: Entry { self }
            public var message: String? { Self.problem(value) }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Items", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Entry.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 74)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    let text = try restored.swiftDeclarations()
    #expect(text.contains("public init?(_ value: Swift.String)"))
    #expect(!text.contains("public init("))
    #expect(text.contains("public static func `problem`(_ value: Swift.String) -> Swift.String?"))
    #expect(text.contains("public var `next`: `Entry` { get }"))
    #expect(text.contains("public var `message`: Swift.String? { get }"))
    let unsupported = source.replacingOccurrences(of: "let path: String", with: "let path: String?")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(unsupported, to: .arm64(.linux)) }
}

@Test func inferredRecordDefaultAcrossFiles() throws {
    let labels = SourceFile(name: "Labels.swift", source: """
        public struct Labels: Codable, Equatable, Sendable {
            public var title: String
            public var first: String
            public var second: String
            public init(title: String = "", first: String = "", second: String = "") {
                self.title = title + "!"
                self.first = first
                self.second = second
            }
        }
        """)
    func compile(_ field: String, mode: Configuration.TypeChecking = .compatible) throws -> ModuleInterface {
        let parent = SourceFile(name: "A.swift", source: """
            public struct Settings: Equatable, Sendable {
                public var user: String
                public var labels \(field)
                public var level: Int?
                public init(user: String, level: Int? = nil) {
                    self.user = user
                    self.level = level
                }
            }
            """)
        var session = Compiler(configuration: .init(typeChecking: mode),
                               module: NativeModule("Defaults", runtime: true)).makeSession()
        session.update(parent)
        session.update(labels)
        _ = try session.compile(to: .arm64(.linux))
        let snapshot = session.moduleInterface
        return try #require(snapshot)
    }
    let api = try compile("= Labels()")
    #expect(api.version == 75)
    #expect(try compile("= Labels()", mode: .fast) == api)
    #expect(try compile(": Labels = Labels()") == api)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: JSONEncoder().encode(api))
    #expect(try restored.swiftDeclarations().contains("var `labels`: `Labels`"))
    #expect(throws: CompilerDiagnostic.self) { try compile("= Labels()", mode: .explicit) }
    #expect(throws: CompilerDiagnostic.self) { try compile("= Unknown()") }
    #expect(throws: CompilerDiagnostic.self) { try compile(": Labels = Unknown()") }
}

@Test func recursiveInferredRecordDefaults() throws {
    let a = SourceFile(name: "A.swift", source: "struct A { var b = B() }")
    let b = SourceFile(name: "B.swift", source: "struct B { var a = A() }")
    for mode in [Configuration.TypeChecking.fast, .compatible] {
        for files in [[a, b], [b, a]] {
            var session = Compiler(configuration: .init(typeChecking: mode),
                                   module: NativeModule("Cycle", runtime: true)).makeSession()
            for file in files { session.update(file) }
            do {
                _ = try session.compile(to: .arm64(.linux))
                Issue.record("expected recursive storage to be rejected")
            } catch let diagnostic as CompilerDiagnostic {
                #expect(diagnostic.message.contains("contains itself"))
                #expect(diagnostic.message.contains("A -> B -> A") || diagnostic.message.contains("B -> A -> B"))
            }
        }
    }
}

@Test func compactRecordStringMethods() throws {
    let source = #"""
        public struct Endpoint: Equatable, Sendable {
            public var group: String
            public var label: String
            public var enabled: Bool
            public var delay: Double?
            public init(group: String, label: String, enabled: Bool, delay: Double? = nil) {
                self.group = group
                self.label = label
                self.enabled = enabled
                self.delay = delay
            }
            public var path: String { Self.path(group: group, label: label) }
            public var description: String {
                guard enabled else { return label }
                if let delay, delay > 0 { return group }
                return path
            }
            public static func path(group: String, label: String) -> String { group + "/" + label }
            public static func accepts(_ text: String) -> Bool {
                (1...12).contains(text.utf8.count) && plain(text)
            }
            private static func plain(_ text: String) -> Bool {
                text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || $0 == "-" }
            }
        }
        """#
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Endpoint.swift", source: source))
    _ = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 92)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("var `path`: Swift.String { get }"))
    #expect(declarations.contains("func `path`(`group` p0: Swift.String, `label` p1: Swift.String) -> Swift.String"))
    #expect(declarations.contains("func `accepts`(_ p0: Swift.String) -> Swift.Bool"))
    #expect(!declarations.contains("plain"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (from, to) in [("\"version\":92", "\"version\":91"),
                       ("\"labels\":[\"group\",\"label\"]", "\"labels\":[\"group\",\"!\"]")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(bad != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    for (from, to) in [("label: String) -> String", "label: String = \"\") -> String"),
                       ("_ text: String) -> Bool", "_ text: String) throws -> Bool"),
                       ("group: group, label: label", "label: label, group: group")] {
        let bad = source.replacingOccurrences(of: from, with: to)
        #expect(bad != source)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
}

@Test func flagsAfterOptionalDouble() throws {
    let source = #"""
        public struct Reading: Equatable, Sendable {
            public var live: Bool
            public var count: Int
            public var sample: Double?
            public var muted: Bool
            public var ready: Bool
            public var dirty: Bool
            public init(live: Bool, count: Int = 0, sample: Double? = nil, muted: Bool = false,
                        ready: Bool = true, dirty: Bool = false) {
                self.live = live
                self.count = count
                self.sample = sample
                self.muted = muted
                self.ready = ready
                self.dirty = dirty
            }
            public var visible: Bool { live && !muted && ready || dirty }
            public var title: String? {
                guard visible else { return nil }
                if dirty { return "Waiting for an update" }
                return "Showing \(count) sample\(count == 1 ? "" : "s")"
            }
        }
        """#
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Reading.swift", source: source))
    let baseline = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 91)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("Swift.Double? = nil"))
    #expect(declarations.contains("Swift.Int = 0"))
    #expect(declarations.contains("Swift.Bool = true"))
    #expect(declarations.contains("Swift.String? { get }"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (from, to) in [("\"version\":91", "\"version\":90"), ("\"booleans\":57", "\"booleans\":56"),
                       ("\"trueDefaults\":16", "\"trueDefaults\":2"),
                       ("\"optionalRealMask\":4", "\"optionalRealMask\":2")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(bad != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let edited = source.replacingOccurrences(of: "ready: Bool = true", with: "ready: Bool = false")
    let file = SourceFile(name: "Reading.swift", source: edited)
    session.update(file)
    let changed = try session.compile(to: target)
    // No call in this module consumes the default. Only clients see it.
    let after = session.moduleInterface
    let updated = try #require(after)
    #expect(try updated.swiftDeclarations() != declarations)
    #expect(changed.bytes == baseline.bytes)
    let fresh = try compiler.compile(sources: [file], to: target)
    #expect(changed.bytes == fresh.bytes)
    for (from, to) in [("Double?", "Int?"), ("Equatable", "Hashable"), ("Equatable", "Equatable, Codable"),
                       ("Int = 0", "Int = 5"), ("muted: Bool", "muted: Bool?")] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
}

@Test func directOptionalListChildAndIntegerText() throws {
    let source = #"""
        public struct Folder: Codable, Equatable, Sendable {
            public var label: String
            public var paths: [String]
            public init(label: String, paths: [String]) {
                self.label = label
                self.paths = paths
            }
        }
        public struct Registry: Equatable, Sendable {
            public var name: String
            public var folder: Folder?
            public var active: Bool
            public var note: String?
            public init(name: String, active: Bool, note: String?) {
                self.name = name
                self.active = active
                self.note = note
            }
            public var hasFolder: Bool { folder != nil }
        }
        extension Registry {
            public static func reason(limit x: Int, in bound: Int) -> String? {
                guard x >= bound else { return nil }
                return "Limit \(x) at \(bound)"
            }
            public static func message(_ x: Int) -> String? {
                x == 0 ? nil : "nonzero"
            }
        }
        """#
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Model", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Registry.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 109)
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let object = try #require(objects["Registry.swift"])
    for suffix in ["6reason5limit2inSSSgSi_SitFZ", "7messageySSSgSiFZ",
                   "6folderAA6FolderVSgvg", "6folderAA6FolderVSgvs"] {
        #expect(object.contains("$s5Model8RegistryV" + suffix + "\0"))
    }
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (old, new) in [("\"version\":109", "\"version\":107"),
                       ("\"directLists\":true", "\"directLists\":false"),
                       ("\"directLists\":true", "\"directLists\":true,\"required\":true")] {
        let invalid = json.replacingOccurrences(of: old, with: new)
        #expect(invalid != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
    for replacement in ["Int = 0)", "Int) throws"] {
        let unsupported = source.replacingOccurrences(of: "in bound: Int)", with: "in bound: " + replacement)
        session.update(SourceFile(name: "Registry.swift", source: unsupported))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    }
}

@Test func optionalFlagRecordField() throws {
    let source = """
        public struct Sample: Equatable, Sendable {
            public var ok: Bool
            public var code: Int
            public var reading: Double?
            public var hot: Bool
            public init(ok: Bool, code: Int, reading: Double?, hot: Bool) {
                self.ok = ok
                self.code = code
                self.reading = reading
                self.hot = hot
            }
        }
        public struct Instrument: Equatable, Sendable {
            public var label: String
            public var sample: Sample?
            public var active: Bool
            public var notes: [String]
            public init(label: String, active: Bool, notes: [String]) {
                self.label = label
                self.active = active
                self.notes = notes
            }
            public var ready: Bool { sample?.ok ?? false }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Model", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Status.swift", source: source))
    _ = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 106)
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: Data(json.utf8))
    #expect(try restored.swiftDeclarations() == api.swiftDeclarations())
    for (old, new) in [("\"version\":106", "\"version\":105"),
                       ("[4,26,18,", "[4,26,1,"), ("\"size\":26", "\"size\":27")] {
        let invalid = json.replacingOccurrences(of: old, with: new)
        #expect(invalid != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
}

@Test func identifiedManagedChild() throws {
    let model = """
        public struct VersionList: Equatable, Sendable {
            public var current: String?
            public var history: [String]
            public var chosen: String?
            public init(current: String?, history: [String], chosen: String?) {
                self.current = current
                self.history = history
                self.chosen = chosen
            }
        }
        public enum CatalogKind: String, Sendable { case first, second }
        public struct CatalogEntry: Identifiable, Equatable, Sendable {
            public var kind: CatalogKind
            public var versions: VersionList
            public var previous: String?
            public var tested: String
            public var active = false
            public var count = 0
            public init(kind: CatalogKind, versions: VersionList, tested: String) {
                self.kind = kind
                self.versions = versions
                self.tested = tested
            }
            public var id: String { kind.rawValue }
            public var inUse: String? { versions.chosen ?? versions.current }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Model", runtime: true))
    var session = compiler.makeSession()
    for identified in [false, true] {
        let source = identified ? model : model.replacingOccurrences(of: "Identifiable, ", with: "")
            .replacingOccurrences(of: "public var id: String { kind.rawValue }", with: "")
            .replacingOccurrences(of: "public var inUse: String? { versions.chosen ?? versions.current }", with: "")
        session.update(SourceFile(name: "Catalog.swift", source: source))
        _ = try session.compile(to: .arm64(.linux))
        let current = session.moduleInterface
        let api = try #require(current)
        #expect(api.version == (identified ? 104 : 103))
        let declarations = try api.swiftDeclarations()
        #expect(declarations.contains("Identifiable") == identified)
        #expect(declarations.contains("inUse") == identified)
        let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
        for (old, new) in [("\"version\":\(api.version)", "\"version\":102"),
                           ("\"spareOffset\":16", "\"spareOffset\":0"),
                           ("\"spareOffset\":16", "\"spareOffset\":-8")] {
            let invalid = json.replacingOccurrences(of: old, with: new)
            #expect(invalid != json)
            let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
            #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
        }
    }
    let factory = """
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        extension CatalogEntry {
            public static func collect(from input: Packet) -> [CatalogEntry]? {
                switch input {
                case .empty: return nil
                case .count: return []
                case .text(let label):
                    let versions = VersionList(current: label, history: [label], chosen: nil)
                    return [CatalogEntry(kind: .second, versions: versions, tested: label)]
                }
            }
        }
        """
    session.update(SourceFile(name: "Factory.swift", source: factory))
    _ = try session.compile(to: .arm64(.linux))
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 105)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public static func " + "`collect`(`from`: `Packet`) -> [`CatalogEntry`]?"))
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let object = try #require(objects["Factory.swift"])
    #expect(object.contains("$s5Model12CatalogEntryV7collect4fromSayACGSgAA6PacketO_tFZ\0"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (old, new) in [("\"version\":105", "\"version\":104"),
                       ("\"listLabel\":\"from\"", "\"listLabel\":\"_\""),
                       ("\"initializer\":false", "\"initializer\":true")] {
        let invalid = json.replacingOccurrences(of: old, with: new)
        #expect(invalid != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
    for unsupported in ["from input: Packet = .empty)", "_ input: Packet)", "from input: Packet) throws"] {
        let invalid = factory.replacingOccurrences(of: "from input: Packet)", with: unsupported)
        session.update(SourceFile(name: "Factory.swift", source: invalid))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
    }
}

@Test func directListPayloadProjections() throws {
    let model = """
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        public struct Roster: Codable, Equatable {
            public var before: [String]
            public var label: String
            public var after: [String]
            public init(before: [String], label: String, after: [String]) {
                self.before = before
                self.label = label
                self.after = after
            }
        }
        """
    let conversion = """
        extension Roster {
            public var packet: Packet {
                if before.count == after.count { return .empty }
                return .text(label)
            }
            public init?(packet: Packet) {
                guard case .text(let text) = packet else { return nil }
                self.init(before: [text], label: text, after: [])
            }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Model", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Roster.swift", source: model))
    for visible in [false, true] {
        let source = visible ? conversion : conversion.replacingOccurrences(of: "public ", with: "")
        session.update(SourceFile(name: "Use.swift", source: source))
        _ = try session.compile(to: .arm64(.linux))
        let current = session.moduleInterface
        let api = try #require(current)
        #expect(api.version == (visible ? 102 : 98))
        let declarations = try api.swiftDeclarations()
        #expect(declarations.contains("public init?(") == visible)
        #expect(declarations.contains("public var `packet`") == visible)
        var objects: [String: String] = [:]
        try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
        let object = try #require(objects["Use.swift"])
        for suffix in ["AA6PacketOvg", "ACSgAA6PacketO_tcfC"] {
            #expect(object.contains("$s5Model6RosterV6packet" + suffix + "\0"))
        }
        if visible {
            let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
            for (old, new) in [("\"version\":102", "\"version\":98"),
                               ("\"initializer\":true", "\"initializer\":true,\"infallible\":true")] {
                let invalid = json.replacingOccurrences(of: old, with: new)
                #expect(invalid != json)
                let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
                #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
            }
        }
    }
}

@Test func scalarRecordPayloadProjections() throws {
    let model = """
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        public struct Metric: Equatable {
            public var active: Bool
            public var count: Int
            public var sample: Double?
            public var muted: Bool
            public init(active: Bool, count: Int, sample: Double?, muted: Bool) {
                self.active = active
                self.count = count
                self.sample = sample
                self.muted = muted
            }
        }
        """
    let conversion = """
        extension Metric {
            public var packet: Packet {
                if active && !muted { return .count(count) }
                return .empty
            }
            public init?(packet: Packet) {
                guard case .count(let n) = packet else { return nil }
                self.init(active: n > 0, count: n, sample: nil, muted: n < 0)
            }
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Model", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Metric.swift", source: model))
    session.update(SourceFile(name: "Conversion.swift", source: conversion))
    let artifact = try session.compile(to: .arm64(.linux))
    let object = String(decoding: artifact.bytes, as: UTF8.self)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 95)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public var `packet`: `Packet` { get }"))
    #expect(declarations.contains("public init?(`packet`: `Packet`)"))
    for suffix in ["AA6PacketOvg", "AA6PacketOvpMV", "ACSgAA6PacketO_tcfC"] {
        #expect(object.contains("$s5Model6MetricV6packet" + suffix + "\0"))
    }
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (from, to) in [("\"version\":95", "\"version\":91"),
                       ("\"initializer\":true", "\"initializer\":true,\"infallible\":true")] {
        let invalid = json.replacingOccurrences(of: from, with: to)
        #expect(invalid != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
    let throwing = conversion.replacingOccurrences(of: "packet: Packet) {", with: "packet: Packet) throws {")
    session.update(SourceFile(name: "Conversion.swift", source: throwing))
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: .arm64(.linux)) }
}

@Test func packedBooleanDefaultsAndLayout() throws {
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    let source = """
        public struct Options: Equatable, Sendable {
            public var x: Bool
            public var y: Bool
            public init(x: Bool = false, y: Bool = true) {
                self.x = x
                self.y = y
            }
            public static let first = Options()
            public static let second: Options = Options(x: true, y: false)
            public static let both = Options(x: true)
            public static let neither = Options(y: false)
        }
        """
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Options.swift", source: source))
    let baseline = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 90)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("Swift.Bool = false"))
    #expect(declarations.contains("Swift.Bool = true"))
    #expect(declarations.contains("public static var `neither`: `Options`"))
    let data = try JSONEncoder().encode(api)
    let json = String(decoding: data, as: UTF8.self)
    for (from, to) in [("\"version\":90", "\"version\":89"), ("\"trueDefaults\":2", "\"trueDefaults\":4"),
                       ("\"defaults\":3", "\"defaults\":1")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        #expect(bad != json)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let edited = source.replacingOccurrences(of: "y: Bool = true", with: "y: Bool = false")
    session.update(SourceFile(name: "Options.swift", source: edited))
    let changed = try session.compile(to: target)
    #expect(changed.bytes != baseline.bytes)
    let fresh = try compiler.compile(sources: [SourceFile(name: "Options.swift", source: edited)], to: target)
    #expect(changed.bytes == fresh.bytes)
    for (from, to) in [
        ("y: Bool = true", "y: Bool"),
        ("Options(y: false)", "Options(z: false)"),
        ("x: Bool = false", "x: Bool = decide()"),
        ("self.x = x", "self.x = !x"),
        ("Equatable", "Hashable"),
        ("Equatable", "Codable, Equatable"),
        ("var x: Bool", "var x: Bool?"),
    ] {
        let invalid = source.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: target) }
    }
}

@Test func recordStaticOptionalStringPair() throws {
    let model = #"""
        import Foundation
        public struct Address: Equatable, Sendable {
            public static let delimiter = "\u{1E}"
            public let city: String
            public let street: String
            public let number: String
            public init(city: String, street: String, number: String) {
                self.city = city
                self.street = street
                self.number = number
            }
            public var line: String { [city, street, number].joined(separator: Self.delimiter) }
            public static func parse(from input: String) -> (city: String, street: String)? {
                if input.contains(delimiter) {
                    let fields = input.components(separatedBy: delimiter)
                    guard fields.count >= 2, !fields[0].isEmpty, !fields[1].isEmpty else { return nil }
                    return (fields[0], fields[1])
                }
                let fields = input.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard fields.count > 2 else { return nil }
                let city = fields.dropLast(2).joined(separator: "-")
                let street = fields[fields.count - 2]
                guard !city.isEmpty, !street.isEmpty else { return nil }
                return (city, street)
            }
        }
        """#
    let client = SourceFile(name: "Relay.swift", source: """
        public func street(_ input: String) -> String? {
            guard let fields = Address.parse(from: input) else { return nil }
            return fields.street
        }
        """)
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Locations", runtime: true))
    var session = compiler.makeSession()
    let source = SourceFile(name: "Address.swift", source: model)
    session.update(client)
    session.update(source)
    let target = Target.arm64(.linux)
    let baseline = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 121)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("public static func `parse`(`from` value: Swift.String) -> (`city`: Swift.String, `street`: Swift.String)?"))
    let symbol = "$s9Locations7AddressV5parse4fromSS4city_SS6streettSgSS_tFZ"
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let owner = try #require(objects[source.name])
    let caller = try #require(objects[client.name])
    #expect(owner.contains(symbol + "\0") && caller.contains(symbol + "\0"))
    #expect(owner.contains("ftls1_string_splitOmitting\0"))
    #expect(!owner.contains("ftls1_string_splitParts\0"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (old, new) in [("\"version\":121", "\"version\":120"), ("\"second\":\"street\"", "\"second\":\"city\""),
                       ("\"first\":\"city\"", "\"first\":\"_\"")] {
        let invalid = json.replacingOccurrences(of: old, with: new)
        #expect(invalid != json)
        let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try decoded.swiftDeclarations() }
    }
    for (old, new) in [("from input: String)", "from input: String = \"\")"),
                       ("omittingEmptySubsequences: false", "omittingEmptySubsequences: 0"),
                       ("omittingEmptySubsequences: false", "maxSplits: 1"),
                       ("(city: String, street: String)?", "(city: String, street: Int)?"),
                       ("(city: String, street: String)?", "(String, String)?")] {
        session.update(SourceFile(name: source.name, source: model.replacingOccurrences(of: old, with: new)))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    let edited = SourceFile(name: source.name, source: model.replacingOccurrences(of: "false", with: "true"))
    session.update(edited)
    let rebuilt = try session.compile(to: target)
    let fresh = try compiler.compile(sources: [client, edited], to: target)
    #expect(rebuilt.bytes == fresh.bytes && rebuilt.bytes != baseline.bytes)
    session.update(source)
    let restored = try session.compile(to: target)
    #expect(restored.bytes == baseline.bytes)
}

@Test func storedStringArrayAcrossFiles() throws {
    let model = """
        public struct Rule: Equatable {
            public let label: String
            public let prefix: String
            public let suffix: String
            public init(label: String, prefix: String, suffix: String) {
                self.label = label
                self.prefix = prefix
                self.suffix = suffix
            }
            public static let paths = ["/usr", "/etc"]
            public static let empty: [String] = []
        }
        """
    let compiler = Compiler(module: NativeModule("Model", runtime: true))
    let client = SourceFile(name: "Use.swift", source: "public func paths() -> [String] { Rule.paths }")
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    session.update(client)
    let file = SourceFile(name: "Rule.swift", source: model)
    session.update(file)
    let baseline = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 96)
    let interface = try api.swiftDeclarations()
    #expect(interface.contains("public static let `paths`: [Swift.String]"))
    #expect(interface.contains("public static let `empty`: [Swift.String]"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    let bad = json.replacingOccurrences(of: "\"version\":96", with: "\"version\":95")
    let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
    #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    let symbol = "$s5Model4RuleV5pathsSaySSGv"
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let caller = try #require(objects[client.name])
    let owner = try #require(objects[file.name])
    #expect(caller.contains(symbol + "gZ\0"))
    #expect(!caller.contains(symbol + "gZ_ftls"))
    for suffix in ["gZ", "gZ_ftls", "au", "pZ", "pZMV"] {
        #expect(owner.contains(symbol + suffix + "\0"))
    }
    for invalid in ["[]", "[1]", "[\"one\", 2]", "[Rule.paths[0]]", "[String(1)]"] {
        let text = model.replacingOccurrences(of: "[\"/usr\", \"/etc\"]", with: invalid)
        session.update(SourceFile(name: file.name, source: text))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    let edited = SourceFile(name: file.name, source: model.replacingOccurrences(of: "/etc", with: "/opt"))
    session.update(edited)
    let rebuilt = try session.compile(to: target)
    let fresh = try compiler.compile(sources: [client, edited], to: target)
    #expect(rebuilt.bytes == fresh.bytes && rebuilt.bytes != baseline.bytes)
    session.update(file)
    let recovered = try session.compile(to: target)
    #expect(recovered.bytes == baseline.bytes)
}

@Test func namespaceStringArraysAndDictionaries() throws {
    let rules = """
        public enum Rules {
            public static let fields = ["region", "tag", "a long tag with spaces", "tag", "é"]
            public static let empty: [String] = []
            public static let prefix = "dev."
            public static func filtered(in source: [String: String], prefix: String) -> [String: String] {
                var result: [String: String] = [:]
                for field in fields {
                    if let text = source[prefix + field], !text.isEmpty { result[field] = text }
                }
                return result
            }
        }
        """
    let relay = """
        public func fields() -> [String] { Rules.fields }
        public func choose(_ source: [String: String]) -> [String: String] {
            Rules.filtered(in: source, prefix: Rules.prefix)
        }
        """
    let target = Target.arm64(.linux)
    let compiler = Compiler(configuration: .init(typeChecking: .compatible),
                            module: NativeModule("Filters", runtime: true))
    let output = SourceFile(name: "Rules.swift", source: rules)
    let input = SourceFile(name: "Relay.swift", source: relay)
    var session = compiler.makeSession()
    session.update(input)
    session.update(output)
    let baseline = try session.compile(to: target)
    let current = session.moduleInterface
    let api = try #require(current)
    #expect(api.version == 118)
    let interface = try api.swiftDeclarations()
    #expect(interface.contains("public static let `fields`: [Swift.String]"))
    #expect(interface.contains("public static let `empty`: [Swift.String]"))
    #expect(interface.contains("public static let `prefix`: Swift.String"))
    #expect(interface.contains("public static func `filtered`(`in` p0: [Swift.String: Swift.String], `prefix` p1: Swift.String) -> [Swift.String: Swift.String]"))
    let header = """
        // swift-interface-format-version: 1.0
        // swift-module-flags: -target aarch64-unknown-linux-gnu -module-name Filters
        import Swift

        """
    let text = SourceFile(name: "Filters.swiftinterface", source: header + interface)
    #expect(try ModuleInterface(swiftInterface: text, platform: .linux) == api)
    let stock = header + """
        public enum Rules {
          public static let fields: [Swift::String]
          public static func filtered(in source: [Swift::String : Swift::String], prefix: Swift::String) -> [Swift::String : Swift::String]
        }
        """
    let stockAPI = try ModuleInterface(swiftInterface: SourceFile(name: text.name, source: stock), platform: .linux)
    #expect(stockAPI.exports.map(\.symbol) == [
        "$s7Filters5RulesO6fieldsSaySSGvgZ", "$s7Filters5RulesO8filtered2in6prefixSDyS2SGAG_SStFZ",
    ])
    for (old, new) in [("let fields", "var fields"), ("[Swift::String]", "[Swift::Int]"),
                       ("Swift::String :", "Swift::Int :"), (": Swift::String]", ": Swift::String]?")] {
        let invalid = SourceFile(name: text.name, source: stock.replacingOccurrences(of: old, with: new))
        #expect(throws: CompilerDiagnostic.self) { try ModuleInterface(swiftInterface: invalid, platform: .linux) }
    }
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (from, to) in [("\"version\":118", "\"version\":117"), ("6fieldsSaySSGvgZ", "6fieldsSSvgZ")] {
        let bad = json.replacingOccurrences(of: from, with: to)
        let stale = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try stale.swiftDeclarations() }
    }
    var objects: [String: String] = [:]
    try session.emitObjects { name, bytes in objects[name] = String(decoding: bytes, as: UTF8.self) }
    let caller = try #require(objects[input.name])
    let owner = try #require(objects[output.name])
    let context = "$s7Filters5RulesO"
    #expect(caller.contains("$s7Filters6chooseySDyS2SGACF\0"))
    #expect(caller.contains(context + "8filtered2in6prefixSDyS2SGAG_SStFZ\0"))
    #expect(owner.contains(context + "Ma\0"))
    #expect(owner.contains("swift_once\0"))
    for key in ["6fieldsSaySSGv", "6prefixSSv"] {
        #expect(caller.contains(context + key + "gZ\0"))
        #expect(!caller.contains(context + key + "gZ_ftls"))
        for suffix in ["gZ", "gZ_ftls", "au", "pZ", "pZMV"] {
            #expect(owner.contains(context + key + suffix + "\0"))
        }
    }
    let consumer = Compiler(module: NativeModule("Client", dependencies: [api], runtime: true))
    let imports = "import Filters\n"
    _ = try consumer.compile(imports + relay, to: target)
    _ = try consumer.compile(imports + "public func count() -> Int { Filters.Rules.fields.count }", to: target)
    _ = try consumer.compile(imports + "public func n() -> Int { choose([:]).count }", to: target)
    #expect(throws: CompilerDiagnostic.self) { try consumer.compile(relay, to: target) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(rules, to: .arm64(.macOS)) }
    let bare = Compiler(module: NativeModule("Filters"))
    #expect(throws: CompilerDiagnostic.self) { try bare.compile(rules, to: target) }
    _ = try compiler.compile("public enum Words { public static let list = [\"only\"] }", to: target)
    for invalid in ["Rules.fields()", "Rules.filtered", "Rules.filtered(in: 1, prefix: \"x\")"] {
        let code = imports + "public func test() -> Int { " + invalid + ".count }"
        #expect(throws: CompilerDiagnostic.self) { try consumer.compile(code, to: target) }
    }
    for invalid in ["[]", "[1]", "[\"tag\", 2]", "[Rules.prefix]", "[String(1)]"] {
        let edit = rules.replacingOccurrences(of: "[\"region\", \"tag\", \"a long tag with spaces\", \"tag\", \"é\"]", with: invalid)
        session.update(SourceFile(name: output.name, source: edit))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    let edit = SourceFile(name: output.name, source: rules.replacingOccurrences(of: "region", with: "city"))
    session.update(edit)
    let rebuilt = try session.compile(to: target)
    let fresh = try compiler.compile(sources: [input, edit], to: target)
    #expect(rebuilt.bytes == fresh.bytes && rebuilt.bytes != baseline.bytes)
    session.update(output)
    let recovered = try session.compile(to: target)
    #expect(recovered.bytes == baseline.bytes)
}

@Test func importedRequiredRecordInterface() throws {
    let definition = """
        public struct Ticket: Codable, Hashable, Sendable {
            public enum Phase: String, Codable, Sendable { case opened, closed }
            public var key: String
            public var phase: Phase
            public var title: String
            public var tags: [String]
            public var note: String?
            public init(key: String, phase: Phase, title: String, tags: [String], note: String?) {
                self.key = key
                self.phase = phase
                self.title = title
                self.tags = tags
                self.note = note
            }
        }
        """
    let source = """
        import Tickets
        public struct Row: Equatable, Sendable {
            public let item: Ticket
            public let index: Int
            public let origin: String?
            public init(item: Ticket, index: Int, origin: String? = nil) {
                self.item = item
                self.index = index
                self.origin = origin
            }
        }
        """
    func emit(_ name: String, _ sources: [String], _ imports: [ModuleInterface] = []) throws -> ModuleInterface {
        let module = NativeModule(name, dependencies: imports, runtime: true)
        var session = Compiler(module: module).makeSession()
        for (i, text) in sources.enumerated() {
            session.update(SourceFile(name: "Unit\(i).swift", source: text))
        }
        _ = try session.compile(to: .arm64(.linux))
        let api = session.moduleInterface
        return try #require(api)
    }
    let tickets = try emit("Tickets", [definition])
    let rows = try emit("Rows", [source], [tickets])
    let data = try JSONEncoder().encode(rows)
    let api = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(api == rows)
    #expect(api.version == 141)
    let header = try api.swiftDeclarations()
    #expect(header.contains("import Tickets\n"))
    #expect(header.contains("public let `item`: `Tickets`.`Ticket`"))
    #expect(header.contains("Swift.String? = nil"))
    let client = "import Rows\npublic func client() -> Int { 1 }"
    _ = try emit("Client", [client], [api, tickets])
    #expect(throws: CompilerDiagnostic.self) { try emit("Client", [client], [api]) }
    let changed = definition.replacingOccurrences(of: "note: String?", with: "note: String")
    let altered = try emit("Tickets", [changed])
    #expect(throws: CompilerDiagnostic.self) { try emit("Client", [client], [api, altered]) }
    let other = try emit("Another", [definition])
    let hidden = source.replacingOccurrences(of: "import Tickets", with: "")
    #expect(throws: CompilerDiagnostic.self) { try emit("Rows", [hidden, "import Tickets"], [tickets]) }
    #expect(throws: CompilerDiagnostic.self) { try emit("Rows", ["import Another\n" + source], [tickets, other]) }
    #expect(throws: CompilerDiagnostic.self) { try emit("Rows", [source, "typealias Ticket = Int"], [tickets]) }
    for wrong in [
        source.replacingOccurrences(of: "let item", with: "var item"),
        source.replacingOccurrences(of: "item: Ticket", with: "item: Ticket?"),
        source.replacingOccurrences(of: "index: Int", with: "index: Ticket"),
        source + "\npublic func unwrap(_ r: Row) -> Ticket { r.item }",
        source + "\npublic func leak(_ r: Row) -> String { r.item.title }",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try emit("Rows", [wrong], [tickets]) }
    }
    // An imported child can drive copy, destroy and equality code.
    // Validate offsets and lane counts before even printing its header.
    let encoded = String(decoding: data, as: UTF8.self)
    for (field, bad) in [
        (#""definingModule":"Tickets""#, #""definingModule":"Rows""#),
        (#""definingModule":"Tickets""#, #""definingModule":"Swift""#),
        (#""version":141"#, #""version":140"#),
        (#""required":true"#, #""required":false"#),
        (#""lanes":9"#, #""lanes":8"#),
        (#""floatingLanes":[]"#, #""floatingLanes":[0]"#),
        (#""size":64"#, #""size":63"#),
        ("[5,64,4,4097,6148,10247,12293]", "[5,64,4,4097,6148,10247]"),
        ("[5,64,4,4097,6148", "[5,64,4,4097,4100"),
        ("[5,64,4,4097,6148", "[5,64,4,4097,6154"),
        ("[5,64,4,4097,6148", "[5,64,4,4097,4294967295"),
    ] {
        let text = encoded.replacingOccurrences(of: field, with: bad)
        try #require(text != encoded)
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(text.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
}
