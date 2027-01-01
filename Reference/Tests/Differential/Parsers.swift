import Foundation
import FTLS
import FTLSParser
import Testing

@Test func nonCanonicalIdentifiersAreLocatedByBothParsers() throws {
    let split = "cafe\u{301}"
    let allowed = SourceFile(name: "Words.swift", source:
        "// \(split)\nfunc café() -> String { \"\(split)\" }")
    for parser: any SourceParser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        _ = try parser.parse(allowed)
        for name in [split, "\u{212A}", "\u{212B}", "\u{60}\(split)\u{60}", "\u{60}\u{212A}\u{60}"] {
            let prefix = "// café\nfunc "
            let denied = SourceFile(name: "Names.swift", source: prefix + name + "() -> Int { 1 }")
            do {
                _ = try parser.parse(denied)
                Issue.record("accepted a non-NFC identifier")
            } catch let error as CompilerDiagnostic {
                #expect(error.file == denied.name)
                #expect(error.offset == prefix.utf8.count)
                #expect(error.message.contains("non-NFC identifier"))
                #expect(error.message.utf8.starts(with: "non-NFC identifier '\(name)'".utf8))
                #expect(error.message.contains("Use NFC"))
                if name.utf8.first == 96 && name.contains("K") {
                    #expect(error.message.contains("Use NFC '\u{60}K\u{60}' (U+004B)"))
                }
            }
        }
    }
}

/// Compare structural order, interned payloads and source offsets independently
/// of allocation order. Byte comparison alone cannot detect location defects.
private func snapshot(_ tree: FileTree) -> [String] {
    var nodes = tree.directives.map { "directive \($0.offset) \($0.text)" }
    func visit(_ id: NodeID) {
        let n = tree[id]
        let children = tree.children(id)
        nodes.append("\(n.kind) \(n.offset) \(tree.text(id)) \(children.count)")
        if let label = tree.associatedLabels[id] { nodes.append("associated label " + label) }
        if let label = tree.secondAssociatedLabels[id] { nodes.append("second label " + label) }
        for child in children { visit(child) }
    }
    nodes += tree.privateNominals.sorted().map { "restricted type " + $0 }
    for offset in tree.restrictions.keys.sorted() {
        nodes.append("\(offset) \(tree.restrictions[offset]!.rawValue)")
    }
    nodes += tree.publicNominals.sorted().map { "public type " + $0 }
    nodes += tree.publicNamespaces.sorted().map { "namespace " + $0 }
    for id in tree.moduleImports + tree.inheritances { visit(id) }
    for property in tree.staticProperties {
        nodes.append("\(property.owner).\(property.name) \(property.isPublic) \(property.type ?? "-") \(property.offset)")
        visit(property.value)
    }
    for record in tree.records {
        nodes.append("\(record.name) \(record.offset) \(record.equatable) \(record.hasInitializer)")
        for field in record.fields {
            if tree.publicFields.contains(field) { nodes.append("public") }
            visit(field)
        }
    }
    for id in tree.aliases + tree.operators + tree.enumerations {
        if tree.caseIterableEnums.contains(id) { nodes.append("CaseIterable") }
        visit(id)
    }
    for f in tree.functions {
        nodes.append("\(f.isPublic) \(f.isThrowing) \(f.owner) \(f.kind) \(f.name) \(f.offset) \(f.endOffset) \(f.result)")
        for p in f.parameters { visit(p) }
        visit(f.body)
    }
    return nodes
}

private func compare(_ files: [SourceFile], configuration: Configuration = .init()) throws {
    let native = NativeParser()
    let reference = SwiftSyntaxParser()
    for file in files {
        let lhs = snapshot(try native.parse(file))
        let rhs = snapshot(try reference.parse(file))
        if lhs != rhs {
            let mismatch = zip(lhs, rhs).first { $0 != $1 }
            Issue.record("\(file.name) first mismatch \(String(describing: mismatch)), counts \(lhs.count) and \(rhs.count)")
        }
    }
    let bytes = try Compiler(configuration: configuration, parser: native).compile(sources: files).bytes
    let expected = try Compiler(configuration: configuration, parser: reference).compile(sources: files).bytes
    #expect(bytes == expected)
}

@Test func delimitedStrings() throws {
    let source = ###"""
        #if os(Linux)
        public func read(_ name: String?) -> String {
            """
            “\(name ?? "the agent")” #if //
              \("inner \(")")")…

            #endif
            /* \u{1f642} "quoted" \
            text
            """
        }
        public func raw(_ x: String) -> String { #"“\#(x)” // /* #if \n"# }
        public func hashes(_ x: String) -> String {
            ##"""
            \#(literal) \##(x) \##n
            """##
        }
        public func nested(_ x: String) -> String {
            "π" + "\("…\(x)”)") /* // #if"
        }
        #else
        let disabled = "\(")") // #if"
        #endif
        """###
    let file = SourceFile(name: "Strings.swift", source: source)
    let a = ConditionalParser(NativeParser(), os: "Linux", architecture: "arm64")
    let b = ConditionalParser(SwiftSyntaxParser(), os: "Linux", architecture: "arm64")
    let native = try a.parse(file)
    let reference = try b.parse(file)
    #expect(snapshot(native) == snapshot(reference))
    let module = NativeModule("Lines", runtime: true)
    let left = try Compiler(parser: a, module: module).compile(source, to: .arm64(.linux))
    let right = try Compiler(parser: b, module: module).compile(source, to: .arm64(.linux))
    #expect(left == right)
    for parser in [a, b] {
        for literal in ["\"\"\"x\n\"\"\"", "\"\"\"\nx\"\"\"", "\"\"\"\n x\n  \"\"\"",
                        "\"\"\"\n  alpha\n \n  beta\n  \"\"\"", "\"\"\"\nx\\\n\"\"\"", "#\"unterminated\""] {
            let bad = SourceFile(name: "Bad.swift", source: "func f() -> String { " + literal + " }")
            #expect(throws: CompilerDiagnostic.self) { try parser.parse(bad) }
        }
    }
}

@Test func examples() throws {
    let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples")
    let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    let inputs = try urls.filter { $0.pathExtension == "swift" }.map {
        SourceFile(name: $0.lastPathComponent, source: try String(contentsOf: $0, encoding: .utf8))
    }
    #expect(inputs.count >= 4)
    try compare(inputs)
}

@Test(arguments: [
    "\u{FEFF}func bom() -> Int32 { 22 }",
    "/* a /* b */ c */ public func f(_ λ: Int32) -> Int32 { λ &* 0b10 &+ 0o77 &- 0xAB_CD }",
    "func f(_ x: Bool) -> Bool { !x || x && (x == false) }",
    "func f(_ x: Double) -> Double { -x / 0x1.8p+1 + 1.0e-2 }",
    "func a() {} \n func b() { a(); return }",
    "func f() -> Int32 { return 10 - 3 - 2 * 4 + 9 / 3 % 2 }",
    "func f() -> Int32 { // a sufficiently long comment to use a vector load\n return 7 }",
    "func f() -> Int32 { let α: Int32 = 3; return α + (α - 1) }",
    "func f(_ n: Int32) -> Int32 { if n != 1 { return 2 } else { return -1 } }",
    "func f(_ n: Int32) -> Int32 { return (n+1)*(n-1) }",
    "func f(_ x: Int32) -> Int32 { var n: Int32 = x; while n > 0 { n = n - 1 }; return n }",
])
func language(_ source: String) throws {
    try compare([SourceFile(name: "probe.swift", source: source)])
}

@Test func foundationInSibling() throws {
    let source = SourceFile(name: "Search.swift", source: """
        public func count(_ text: String, _ key: String) -> Int {
            guard let match = text.dropFirst().range(of: key) else { return 0 }
            return text.components(separatedBy: key).count
        }
        """)
    let module = NativeModule("Search", runtime: true)
    let configuration = Configuration(typeChecking: .compatible)
    let native = Compiler(configuration: configuration, module: module)
    let reference = Compiler(configuration: configuration, parser: SwiftSyntaxParser(), module: module)
    let files = [source, SourceFile(name: "Other.swift", source: "import Foundation")]
    let a = try native.compile(sources: files, to: .arm64(.linux))
    let b = try reference.compile(sources: files, to: .arm64(.linux))
    #expect(a.bytes == b.bytes)
    #expect(throws: CompilerDiagnostic.self) { try reference.compile(sources: [source], to: .arm64(.linux)) }
}

@Test func generated() throws {
    let operators = ["+", "-", "*", "&+", "&-", "&*", "%", "/"]
    var lines = [String]()
    for (i, first) in operators.enumerated() {
        for (j, second) in operators.enumerated() {
            lines.append("func f\(i)_\(j)(_ x: Int32) -> Int32 { x \(first) 3 \(second) 2 }")
        }
    }
    try compare([SourceFile(name: "operators.swift", source: lines.joined(separator: "\n"))])
}

@Test(arguments: [
    "func f() { var x: Int32= 1 }", "func f() -> Int32 { return 4 + }", "func f() -> Bool { 1 < 2 < 3 }",
    "func f() { let x = 1 }", "func f() -> Int32 { 0x }",
    "func f() -> Int32 { return 1 2 }", "func bad(_ x: Int32) -> Int32 { x+ 1 }",
    "func bad\u{a0}name() {}", "func \u{201c}name\u{201d}() {}",
    "func f() { /* unterminated }", "func f() { return 1 + missing }",
])
func rejection(_ source: String) {
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(source) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler(parser: SwiftSyntaxParser()).compile(source) }
}

@Test func inferredLocals() throws {
    let source = "func f(_ a: Float) -> Float { var b = 2 * a; let c = b / 3; b = c; return b }"
    try compare([SourceFile(name: "infer.swift", source: source)], configuration: .init(typeChecking: .fast))
}

@Test func matrices() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tests/ThreeCore")
    let inputs = try ["Matrix4.swift", "RotationSubset.swift", "Probes.swift"].map { file in
        SourceFile(name: file, source: try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8))
    }
    try compare(inputs, configuration: .init(typeChecking: .fast))
}

@Test func values() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tests/Values/Operations.swift")
    try compare([SourceFile(name: "Values", source: String(contentsOf: url, encoding: .utf8))],
                configuration: .init(typeChecking: .fast))
}

@Test func expressionAtLimit() throws {
    let terms = Array(repeating: "1", count: 64).joined(separator: " + ")
    try compare([SourceFile(name: "Chain", source: "func sum() -> Int32 { \(terms) }")])
}

@Test func rotationAndGeometry() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Tests")
    let inputs = try ["ThreeCore/Matrix4.swift", "Rotation/Rotation.swift", "Rotation/EulerProbes.swift",
                      "Geometry/Ray.swift", "Geometry/Vertex.swift", "Geometry/GeometryProbes.swift"].map { file in
        SourceFile(name: file, source: try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8))
    }
    try compare(inputs, configuration: .init(typeChecking: .fast))
}

@Test func proofComments() throws {
    let file = SourceFile(name: "clamp.swift", source: """
        /* // ftls:prove ignored() -> 0...0 */
        // π
        // ftls:prove f(x: *) -> 0...127
        func f(_ x: Int8) -> Int8 { if x < 0 { return 0 }; return x }
        """)
    try compare([file])
    let compiler = Compiler(parser: SwiftSyntaxParser(), plugins: [RangeProofs()])
    let artifact = try compiler.compile(sources: [file])
    #expect(artifact.metrics.pluginChecks == 1)
}

@Test func malformedProofComments() throws {
    for prefix in ["/// ftls:prove", "// FTLS:prove", "//// ftls:prove", "// ftls :prove"] {
        let input = """
            // ftls:prove f() -> 1...1
            func f() -> Int32 { 1 }
            \(prefix) g() -> 2...2
            func g() -> Int32 { 1 }
            """
        try compare([SourceFile(name: "Proof.swift", source: input)])
        for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
            let compiler = Compiler(parser: parser, plugins: [RangeProofs()])
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(input) }
        }
    }
}

@Test func moduleSymbolsAndImports() throws {
    let file = SourceFile(name: "Source", source: """
        import Helpers
        public func apply(_ x: Int) -> Int { transform(x, by: 2) }
        func hidden() -> Int { apply(3) }
        """)
    let helpers = ModuleInterface(name: "Helpers", platform: .linux, exports: [
        .init(name: "transform", labels: ["_", "by"], parameters: ["Int", "Int"], result: "Int", symbol: "transformInt"),
    ])
    let module = NativeModule("Example", dependencies: [helpers])
    let native = try NativeParser().parse(file)
    let reference = try SwiftSyntaxParser().parse(file)
    #expect(snapshot(native) == snapshot(reference))
    let expected = try Compiler(module: module).compile(file.source, to: .arm64(.linux))
    let other = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(file.source, to: .arm64(.linux))
    #expect(other == expected)
}

@Test func scalarRanges() throws {
    try compare([SourceFile(name: "Ranges.swift", source: #"""
        public func isLower(_ c: Unicode.Scalar) -> Bool {
            c == "\t" || ("a"..."z").contains(c) || ("λ"..<"\u{1F640}").contains(c)
        }
        """#)])
}

@Test func tupleSwitchBinding() throws {
    try compare([SourceFile(name: "Tuple.swift", source: """
        public func pick(_ a: Bool, _ b: Bool) -> Int32 {
            let selected: Int32 = switch (a, b) {
            case (false, false): 10
            case (true, false), (false, true): 20
            case (true, true): 30
            }
            return selected
        }
        """)])
}

@Test func switchRanges() throws {
    try compare([SourceFile(name: "Ranges.swift", source: #"""
        func position(_ c: Unicode.Scalar) -> UInt32? {
            switch c {
            case "α" ... "ω": return c.value - 945
            default: return nil
            }
        }
        func digit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            default: nil
            }
        }
        """#)])
}

@Test func conditionalAdapter() throws {
    let file = SourceFile(name: "Input", source: """
        #if os(Linux) && FAST
        func selected() -> Int { 7 }
        #else
        func other() -> Bool { false }
        #endif
        """)
    let a = ConditionalParser(os: "Linux", architecture: "arm64", defines: ["FAST"])
    let b = ConditionalParser(SwiftSyntaxParser(), os: "Linux", architecture: "arm64", defines: ["FAST"])
    #expect(try snapshot(a.parse(file)) == snapshot(b.parse(file)))
}

@Test func nativeEnumExports() throws {
    let source = SourceFile(name: "Protocol.swift", source: #"""
        public enum Transport: String, CaseIterable, Sendable {
            case stream, datagram
            public static let legacy = "older protocol"
            public static let wire: String = "wire"
            public static var names: [String] { allCases.map(\.rawValue) + [legacy, wire] }
            public func accepts(_ scheme: String) -> Bool {
                let plain = !scheme.contains(":")
                return switch self {
                case .stream: scheme.hasPrefix("tcp:") || plain
                case .datagram: scheme.hasPrefix("udp:")
                }
            }
            public var title: String {
                switch self {
                case .stream: "TCP"
                case .datagram: "UDP"
                }
            }
        }
        """#)
    let module = NativeModule("TransportLogic", runtime: true, enumBodies: true)
    let config = Configuration(typeChecking: .fast)
    let native = Compiler(configuration: config, module: module)
    let reference = Compiler(configuration: config, parser: SwiftSyntaxParser(), module: module)
    #expect(try snapshot(native.parser.parse(source)) == snapshot(reference.parser.parse(source)))
    for target in [Target.arm64(.linux), .arm64(.macOS)] {
        let lhs = try native.compile(sources: [source], to: target)
        let rhs = try reference.compile(sources: [source], to: target)
        #expect(lhs.bytes == rhs.bytes)
    }
}

@Test func stringRawValues() throws {
    let text = """
        public enum State: String, Equatable, Sendable {
            case waiting, ready = "prêt"
            public var title: String { self.rawValue }
        }
        """
    let file = SourceFile(name: "State.swift", source: text)
    let native = try NativeParser().parse(file)
    let reference = try SwiftSyntaxParser().parse(file)
    #expect(snapshot(native) == snapshot(reference))
    #expect(native.stringRawValues[native.enumerations[0]] == ["waiting", "prêt"])
    #expect(reference.stringRawValues[reference.enumerations[0]] == ["waiting", "prêt"])
    let module = NativeModule("Statuses", runtime: true, enumBodies: true)
    let target = Target.arm64(.linux)
    let a = try Compiler(module: module).compile(text, to: target)
    let b = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: target)
    #expect(a == b)
}

@Test func borrowedProtocolGetter() throws {
    let source = """
        public protocol Gate {
            func close()
            var open: Bool { get }
        }
        public func read(_ gate: any Gate) -> Bool { return gate.open }
        """
    let module = NativeModule("Doors", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    let isolated = "@MainActor " + source.replacingOccurrences(of: "public func", with: "@MainActor public func")
    let first = try Compiler(module: module).compile(isolated, to: .arm64(.linux))
    let second = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(isolated, to: .arm64(.linux))
    #expect(first == second)
    let bound = isolated.replacingOccurrences(of: "protocol Gate", with: "protocol Gate: AnyObject")
    let pair = try Compiler(module: module).compile(bound, to: .arm64(.linux))
    let other = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(bound, to: .arm64(.linux))
    #expect(pair == other)
    #expect(pair != first)
    for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        let compiler = Compiler(parser: parser, module: module)
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile("@MainActor " + source, to: .arm64(.linux))
        }
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(isolated + "\n@MainActor public func other() -> Bool { true }", to: .arm64(.linux))
        }
    }
}

@Test func protocolRequirements() throws {
    let file = SourceFile(name: "Requirements.swift", source: """
        @MainActor public protocol Catalog {
            func read(path: String) -> String
            func write(path: String, text: String)
            func cached(path: String) -> String
        }
        public extension Catalog {
            func cached(path key: String) -> String { read(path: "saved/" + key) }
            func fetch(_ key: String) -> String {
                let recent: String = cached(path: key)
                if !recent.isEmpty { return recent }
                let prior: String = read(path: key)
                guard !prior.isEmpty else { return "" }
                write(path: "saved/" + key, text: prior)
                return prior
            }
        }
        public protocol Stream: AnyObject {
            var onChange: (@MainActor () -> Void)? { get set }
            var waiting: (@Sendable (Bool) -> Void)? { get }
            func start(heard: @escaping @Sendable ([Float]) -> Void,
                       level: @escaping @MainActor @Sendable (Double) -> Void) async throws
            func stop(_ finished: @escaping @Sendable () -> Void)
        }
        @MainActor public protocol Visitor {
            func visit(_ text: String)
            func reset()
            func ready() -> Bool
            var reconnects: Bool { get }
            var weight: Int { get }
            func join(name: String) -> Int32
            func join(name: String, tags: [String: String]) -> Int32
        }
        public extension Visitor {
            func reset() {}
            func ready() -> Bool { true }
            var reconnects: Bool { false }
            var weight: Int { get { 4 * 3 } }
            func join(name local: String, tags: [String: String]) -> Int32 { join(name: local) }
        }
        @MainActor public protocol Source: AnyObject {
            var name: String { get }
            func fetch(limit: Int) async throws -> String
        }
        public protocol Marker: Sendable {
            func score(_ value: Double) -> Double
        }
        """)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.protocols == b.protocols)
    #expect(snapshot(a) == snapshot(b))
    let module = NativeModule("Services", runtime: true)
    let native = try Compiler(module: module).compile(file.source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(file.source, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func immutableRootClasses() throws {
    let source = """
        public final class Box {
            public let item: Point
            public init(_ input: Point) { self.item = input; }
        }
        public final class Point {
            public let value: Int; public init(_ value: Int) { self.value = value }
        }
        """
    let file = SourceFile(name: "Cells.swift", source: source)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classOffsets.map(\.fieldType) == b.classOffsets.map(\.fieldType))
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    let setter = source.replacingOccurrences(of: "let item", with: "private(set) var item")
    let restricted = SourceFile(name: file.name, source: setter)
    let parsed = try NativeParser().parse(restricted)
    let adapted = try SwiftSyntaxParser().parse(restricted)
    #expect(parsed.rootClasses == adapted.rootClasses)
    #expect(parsed.rootClasses.first?.privateSetters == ["item"])
    let object = try Compiler(module: module).compile(setter, to: .arm64(.linux))
    let other = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(setter, to: .arm64(.linux))
    #expect(object == other)
    for (token, replacement) in [("let item", "private(set) let item"), ("_ input", "_ self"),
                                 ("self.item = input", "self.item = input; log()"),
                                 ("class Box", "class Box: Parent"), ("_ input: Point", "_ input: Int")] {
        let bad = SourceFile(name: file.name, source: source.replacingOccurrences(of: token, with: replacement))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func finalClassMethods() throws {
    let source = """
        public final class Meter {
            public var amount: Int
            public init(_ input: Int) { self.amount = input }
            public func reset() { amount = 0 }
            deinit { reset() }
            public final func raise(by step: Int) -> Int {
                self.amount = amount + step
                return self.amount
            }
        }
        """
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    for prefix in ["@MainActor public", "public static", "public mutating", "private", "public override"] {
        let file = SourceFile(name: "Input.swift", source: source.replacingOccurrences(of: "public func", with: prefix + " func"))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(file) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(file) }
    }
}

@Test func deinitializerBodies() throws {
    let source = """
        public final class Point {
            public var value: Int
            public init(_ value: Int) { self.value = value }
            deinit { self.value = value + 1 }
        }
        public final class Box {
            public let point: Point
            public init(_ point: Point) { self.point = point }
            deinit { let p: Point = self.point; if p.value == 0 { return }; p.value = 4 }
        }
        """
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    for modifier in ["isolated deinit", "deinit async", "deinit {} deinit", "public deinit", "@MainActor deinit"] {
        let bad = SourceFile(name: "Cells.swift", source: source.replacingOccurrences(of: "deinit", with: modifier))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func mutableRootClasses() throws {
    let source = """
        public final class Point {
            public var value: Int
            public init(_ value: Int) { self.value = value }
        }
        public final class Box {
            public var item: Point
            public init(_ item: Point) { self.item = item }
        }
        public func update(_ b: Box, _ p: Point) -> Int {
            p.value = b.item.value
            b.item = p
            return b.item.value
        }
        """
    let file = SourceFile(name: "Cells.swift", source: source)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.rootClasses.map(\.mutable) == [true, true])
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    for field in ["var item: Point { didSet {} }", "weak var item: Point?", "var item: Point = Point(0)"] {
        let bad = SourceFile(name: file.name, source: source.replacingOccurrences(of: "var item: Point", with: field))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func throwingClassReferences() throws {
    let source = """
        public final class Point {
            public let value: Int
            public init(_ value: Int) { self.value = value }
        }
        public final class Box {
            public let item: Point
            public init(_ input: Point) { self.item = input }
        }
        public func checked(_ p: Point, _ fail: Bool, _ error: any Error) throws -> Point {
            let first = Point(42)
            if fail { throw error }
            guard p.value > 0 else { return first }
            return p
        }
        public func wrap(_ p: Point, _ fail: Bool, _ error: any Error) throws -> Box {
            let prior = Box(p)
            return Box(try checked(prior.item, fail, error))
        }
        """
    let input = SourceFile(name: "Classes.swift", source: source)
    let a = try NativeParser().parse(input)
    let b = try SwiftSyntaxParser().parse(input)
    #expect(a.rootClasses == b.rootClasses)
    #expect(snapshot(a) == snapshot(b))
    let module = NativeModule("Cells", runtime: true)
    let options = Configuration(typeChecking: .compatible)
    let native = try Compiler(configuration: options, module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(configuration: options, parser: SwiftSyntaxParser(), module: module)
        .compile(source, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func describedPODRecords() throws {
    let file = SourceFile(name: "Segments.swift", source: """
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
        """)
    let module = NativeModule("Measurements", runtime: true)
    let config = Configuration(typeChecking: .compatible)
    let native = Compiler(configuration: config, module: module)
    let reference = Compiler(configuration: config, parser: SwiftSyntaxParser(), module: module)
    let actual = try native.compile(sources: [file], to: .arm64(.linux))
    let expected = try reference.compile(sources: [file], to: .arm64(.linux))
    #expect(actual.bytes == expected.bytes)
}

@Test func errorConformances() throws {
    let file = SourceFile(name: "Refusal.swift", source: """
        public struct Refusal: Error, Sendable, CustomStringConvertible {
            public let reason: String
            public init(_ reason: String) { self.reason = reason }
            public var description: String { reason }
        }
        """)
    let module = NativeModule("Failures", runtime: true)
    let config = Configuration(typeChecking: .compatible)
    let native = Compiler(configuration: config, module: module)
    let reference = Compiler(configuration: config, parser: SwiftSyntaxParser(), module: module)
    let actual = try native.compile(sources: [file], to: .arm64(.linux))
    let expected = try reference.compile(sources: [file], to: .arm64(.linux))
    #expect(actual.bytes == expected.bytes)
}

@Test func shiftsAndUnitStride() throws {
    let text = """
        func fold(_ x: UInt8, _ n: Int) -> UInt8 {
            var z = ~x
            z ^= x & 15 | x >> n
            for j in stride(from: 7, through: 0, by: -1) { z |= x << j }
            for i in 0...n { z >>= i }
            return z
        }
        """
    try compare([.init(name: "Bits.swift", source: text)], configuration: .init(typeChecking: .fast))
}

@Test func nativeArraySyntax() throws {
    let file = SourceFile(name: "Arrays.swift", source: """
        public func bytes(_ data: [UInt8], count: Int) -> [UInt8] {
            var a = [UInt8](repeating: 0, count: count)
            for byte in data {
                for _ in 0..<count {
                    let b = a.removeFirst()
                    a.append(byte ^ b)
                }
            }
            return a
        }
        """)
    let lhs = snapshot(try NativeParser().parse(file))
    let rhs = snapshot(try SwiftSyntaxParser().parse(file))
    #expect(lhs == rhs)
    let options = Configuration(typeChecking: .fast)
    let module = NativeModule("Bytes", runtime: true)
    let native = Compiler(configuration: options, module: module)
    let reference = Compiler(configuration: options, parser: SwiftSyntaxParser(), module: module)
    let actual = try native.compile(sources: [file], to: .arm64(.linux))
    let expected = try reference.compile(sources: [file], to: .arm64(.linux))
    #expect(actual.bytes == expected.bytes)
}

@Test func nativeOwnershipSyntax() throws {
    let file = SourceFile(name: "Text.swift", source: #"""
        public func mapped(_ a: String?, _ suffix: String) -> String? {
            a.map { $0 + suffix }.flatMap { text in text.isEmpty ? nil : text }
        }
        struct Details { let name: String }
        struct Row { let details: Details; let note: String? }
        public func chainedName(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: text ?? "empty"), note: text) : nil
            return row?.note?.uppercased().lowercased()
        }
        public func chainedWords(_ words: [String]?, _ fallback: String?) -> String? {
            words?.filter { !$0.isEmpty }.joined(separator: fallback?.uppercased() ?? ",")
        }
        public func chainedItem(_ words: [String]?, _ index: Int) -> String? {
            words?[index].uppercased()
        }
        extension String {
            var nonemptyName: String? { self.isEmpty ? nil : self }
            var folded: String { self.lowercased() }
        }
        public func cleanNames(_ words: [String]?) -> [String] {
            words?.compactMap(\.nonemptyName) ?? []
        }
        public func chainedProjection(_ words: [String]?) -> [Int] {
            words?.map(\.count) ?? []
        }
        public func flattened(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: "fallback"), note: text) : nil
            return row?.note
        }
        public func project(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: text ?? "empty"), note: text) : nil
            return row.map(\.details.name)
        }
        public func extractNote(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: "row"), note: text) : nil
            return row.flatMap(\.note)
        }
        public func strings(_ words: [String]) -> [String] {
            words.compactMap { $0.isEmpty ? nil : $0 + "!" }
        }
        public func readings(_ values: [Int]) -> String {
            values.map { String($0) }.joined(separator: ", ")
        }
        func labels(_ value: String) -> (name: String, extra: String?) {
            if value.isEmpty { return (value, nil) }
            return (value + "!", value)
        }
        func labelPair(_ value: String) -> (first: String, last: String)? {
            guard !value.isEmpty else { return nil }
            let (name, extra) = labels(value)
            return (name, extra ?? "unused")
        }
        public func combineLabels(_ value: String) -> String {
            guard let result = labelPair(value) else { return "empty" }
            return result.first + result.1
        }
        public func wordLengths(_ words: [String]) -> [Int] { words.map(\.count) }
        public func snapshotFilter(_ input: [Int]) -> [Int] {
            var working = input
            return working.filter({ working.removeFirst() == $0 })
        }
        public func selected(_ input: [Int], _ threshold: Int) -> [Int] {
            input.filter { value in value > threshold }.map(\.self)
        }
        public func truth(_ flags: [Bool]) -> Int {
            let all = flags.allSatisfy(\.self)
            let some = flags.contains(where: \.self)
            return flags.filter(\.self).count + (all ? 1000 : 0) + (some ? 100 : 0)
        }
        public func positive(_ bytes: [UInt8]) -> [Int] {
            bytes.compactMap({ $0 > 0 ? Int($0) : nil })
        }
        enum RouteKind: String {
            case local
            case hosted = "remote-💻-connection"
            init?(wire: String) {
                switch wire {
                case "here": self = .local
                case "there": self = .hosted
                default: self.init(rawValue: wire)
                }
            }
        }
        struct Request {
            let payload: Payload
            struct Payload {
                let name: String
                let data: [String]
                init?(text: String, accept: Bool) {
                    self.name = text + "!"
                    guard accept else { return nil }
                    self.data = [text]
                    if text.isEmpty { return nil }
                }
            }
        }
        extension Request.Payload {
            init?(_ text: String) { self.init(text: text, accept: text != "skip") }
        }
        public func parseRoute(_ text: String) -> String? {
            guard let kind = RouteKind(wire: text) else { return nil }
            return kind.rawValue
        }
        public func parseName(_ text: String) -> String? {
            Request.Payload(text)?.name
        }
        public func matchingPart(_ text: String, _ skip: Bool) -> Bool {
            text.split(separator: "/", omittingEmptySubsequences: skip).dropFirst().contains { ["", "a", "é"].contains($0) }
        }
        public func validParts(_ text: String) -> Bool {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            return parts.dropFirst().allSatisfy { !$0.isEmpty }
        }
        public func matchPosition(_ values: [String]) -> Int {
            values.dropFirst().firstIndex { $0 == "a" } ?? -1
        }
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
        public func interveningCount(_ rows: [String], _ previous: [String]) -> Int {
            let retained = Set(previous)
            let last = rows.lastIndex { retained.contains($0) } ?? -1
            return rows.prefix(last + 1).filter { !retained.contains($0) }.count
        }
        public func latestNonzero(_ values: [Int], _ n: Int) -> Int {
            values.prefix(n).lastIndex(where: { $0 != 0 }) ?? -1
        }
        public func latestTail(_ values: [Int]) -> Int {
            values.dropFirst().lastIndex { value in value < 0 } ?? -1
        }
        public func latestDivisor(_ values: [Int]) -> Int {
            values.lastIndex { 88 / $0 == 11 } ?? -1
        }
        public func firstNonempty(_ values: [String], _ n: Int) -> String? {
            values.prefix(n).first { !$0.isEmpty }
        }
        public func missingCount(_ values: [String], _ retained: [String]) -> Int {
            let present = Set(retained)
            return values.filter { !present.contains($0) }.count
        }
        public func membership(_ a: [String], _ b: [String], _ key: String) -> Int {
            var values = Set(a)
            let snapshot = values
            values = Set(b)
            if values == snapshot { return values.count }
            if snapshot.contains(key) { return -1 }
            if values.isEmpty { return -2 }
            return Set(a + b).contains(key) ? -3 : -4
        }
        public func distinctString(_ values: [String]) -> Int { Set(values).count }
        public func distinctInt(_ values: [Int]) -> Int { Set(values).count }
        public func distinctUInt8(_ values: [UInt8]) -> Int { Set(values).count }
        public func distinctBool(_ values: [Bool]) -> Int { Set(values).count }
        public func combined(_ a: [String], _ b: [String]) -> Int {
            Set(a + b).count
        }
        public func picked(_ head: String, _ words: [String]) -> String? {
            var local = words
            for word in [head] + local where !word.isEmpty {
                local.append("added")
                for prefix in ["+", "-"] where word.hasPrefix(prefix) {
                    return word
                }
            }
            return nil
        }
        public func walk(_ words: [String]) -> String {
            var pending = words
            var result = ""
            while let item = pending.first, !item.isEmpty {
                pending.removeFirst()
                if item == "stop" { break }
                else if item == "skip" { continue }
                result += item
            }
            return result
        }
        struct Contact {
            private let raw: String
            init(_ text: String) { raw = text }
            private static func head(_ text: String) -> String {
                switch text {
                case "é":
                    let result = "matched"
                    return result
                default:
                    return text
                }
            }
        }
        extension Contact {
            func parts() -> String? {
                guard let at = raw.firstIndex(of: "@") else { return nil }
                if at == raw.startIndex { return String(raw[...at]) }
                let left = Contact.head(String(raw[..<at]))
                return left + ":" + String(raw[raw.index(after: at)...])
            }
        }
        public func separate(_ text: String) -> String? { Contact(text).parts() }
        struct Catalog {
            static let base = 11
            static let prefix: String = "marker"
            var names: [String] = []
            var revision: Int = 3
            let seed: Int = 8
            init(_ list: [String]) {
                self.names = list
                revision += seed
            }
        }
        public func match(_ names: [String], for minimum: Int) -> String? {
            let catalog = Catalog(names)
            if catalog.revision != Catalog.base || Catalog.prefix.isEmpty { return nil }
            return catalog.names.first { $0.count >= minimum }
        }
        public func wordLength(_ input: [String], _ seed: Int) -> Int {
            input.reduce(seed) { $0 + $1.count }
        }
        public func lastWord(_ input: [String]) -> String? {
            var found: String?
            for word in input where !word.isEmpty { found = word }
            return found
        }
        public func firstWord(_ input: [String]) -> Int {
            input.firstIndex(where: { !$0.isEmpty }) ?? -1
        }
        public func firstSmall(_ input: [Int]) -> Int {
            input.first(where: { value in 12 / value > 3 }) ?? -1
        }
        public func firstTrue(_ input: [Bool]) -> Bool {
            input.first(where: \.self) ?? false
        }
        public func hasSmall(_ input: [Int]) -> Bool {
            if input.contains(where: { value in 12 / value > 3 }) { return true }
            return false
        }
        public func allLarge(_ input: [Int]) -> Bool {
            input.allSatisfy { 12 / $0 <= 3 }
        }
        public func keepUnicode(_ input: [UInt8], _ suffix: String) -> [UInt8] {
            input.filter { ("λ" + suffix).count == Int($0) }
        }
        struct Grid {
            let map: Bool
            let flatMap: [UInt8]
        }
        func inspect(_ grid: Grid) -> UInt8 {
            if grid.map {
                for item in grid.flatMap { return item }
            }
            return 0
        }
        func parenthesized(_ value: UInt8?) -> Bool {
            if (value.map { $0 > 0 } ?? false) { return true }
            return false
        }
        public func grouped(_ n: Int32) -> Int32 {
            var result: Int32 = 0
            for i in 0..<n {
                switch i {
                case 0, 1: continue
                case 2...3: break
                default: return result + i
                }
                result += 10
            }
            return result
        }
        enum Choice: String {
            case first, second, third
            var number: Int {
                switch self {
                case .first, .second: return 1
                case .third: break
                }
                return 2
            }
        }
        public func choiceNumber() -> Int { Choice.third.number }
        public func implicit(_ n: UInt8) -> UInt8 {
            switch n { case 1, 2, 3...5: 5 default: 7 }
        }
        public func classify(_ text: String) -> [UInt8]? {
            var values: [UInt8] = []
            for c in text.utf8 {
                switch c {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): values.append(c - UInt8(ascii: "0"))
                case 45, 43: values.append(42)
                case 32: continue
                default: return nil
                }
            }
            return values
        }
        public func pair(_ input: String, _ flag: Bool, _ divisor: Int) -> String {
            let (word, n) = flag ? (input + "!", 2) : (input, 9 / divisor)
            let (_, result) = (word + input, word)
            return "\(result) \(n)"
        }
        public func digits(_ text: String) -> Int {
            guard let first = text.firstIndex(where: \.isNumber),
                  let last = text.lastIndex(where: { $0.isNumber }) else { return 0 }
            return text[first...last].prefix(while: \.isNumber).utf8.count
        }
        public func firstPart(_ text: String, _ omit: Bool) -> String {
            String(text.split(separator: "/", omittingEmptySubsequences: omit).first ?? "fallback")
        }
        public func bumped(_ a: [UInt8], _ offset: Int) -> [Int] {
            a.map { value in Int(value) + offset }
        }
        public func maybe(_ a: String?, _ b: String?) -> String {
            guard let a, let other = b, !a.isEmpty else { return "none" }
            if let bound = b { return "\(a + other):\(bound)" }
            return ""
        }
        public func message(_ value: String) -> String {
            var result = value
            while result.count > 1, result.hasSuffix("/") { result.removeLast() }
            let bytes = Array(result.utf8)
            return "📱\(String(decoding: bytes, as: UTF8.self))\n\(result.count) \("nested \(value)")"
        }
        """#)
    let lhs = snapshot(try NativeParser().parse(file))
    let rhs = snapshot(try SwiftSyntaxParser().parse(file))
    #expect(lhs == rhs)
    let options = Configuration(typeChecking: .compatible)
    let module = NativeModule("Text", runtime: true)
    let native = Compiler(configuration: options, module: module)
    let reference = Compiler(configuration: options, parser: SwiftSyntaxParser(), module: module)
    let actual = try native.compile(sources: [file], to: .arm64(.linux))
    let expected = try reference.compile(sources: [file], to: .arm64(.linux))
    #expect(actual.bytes == expected.bytes)
}

@Test func associatedValues() throws {
    let source = SourceFile(name: "Payload.swift", source: """
        enum Reading: Equatable {
            case missing, value(number: Int32), enabled(Bool)
        }
        func reading(_ n: Int32) -> Reading {
            if n == 0 { return .missing }
            if n < 0 { return .enabled(n == -1) }
            return Reading.value(number: n)
        }
        public func payload(_ n: Int32) -> Int32 {
            let sample: Reading = reading(n)
            if case .missing = sample { return 70 }
            if case let .value(number: x) = sample, x > 10 { return x }
            return switch sample {
            case .missing: -1
            case .value(let x): x + 3
            case let .enabled(flag): flag ? 25 : 9
            }
        }
        public func compareReadings(_ m: Int32, _ n: Int32) -> Bool {
            reading(m) == reading(n)
        }
        struct Detail { let text: String }
        enum Element: Equatable {
            case null
            case string(String)
            case strings([String])
            case number(Int)
            var string: String? {
                if case .string(let s) = self { return s }
                return nil
            }
        }
        enum Wrapper { case detail(Detail), element(Element) }
        func element(_ value: String, _ tag: Int) -> Element {
            if tag == 0 { return .null }
            if tag == 1 { return .string(value + "!") }
            if tag == 2 { return .strings([value, value]) }
            return .number(tag)
        }
        public func sameElement(_ a: String, _ b: String, _ x: Int, _ y: Int) -> Bool {
            element(a, x) == element(b, y)
        }
        public func describe(_ value: String, _ tag: Int) -> String {
            switch element(value, tag) {
            case .null: "nil"
            case .string(let s): s
            case let .strings(names): names.joined(separator: "/")
            case .number(let n): String(n)
            }
        }
        public func elementText(_ text: String, _ tag: Int) -> String? {
            element(text, tag).string
        }
        public func nestedText(_ text: String, _ tag: Int) -> String? {
            let first = Wrapper.detail(Detail(text: text + "!"))
            let second = Wrapper.element(element(text, tag))
            guard case .detail(let record) = first, case .element(let value) = second else { return nil }
            return value.string.map { $0 + record.text }
        }
        public func capturePayload(_ text: String, _ tag: Int) -> String? {
            var input = element(text, tag)
            guard tag != 0, case let .strings(words) = input, !words.isEmpty else { return nil }
            input = .string("overwritten")
            return words[0]
        }
        public func selectPayload(_ text: String, _ tag: Int) -> String? {
            if tag > 0, case .string(let value) = element(text, tag) { return value }
            return nil
        }
        """)
    let module = NativeModule("Payload", runtime: true)
    let options = Configuration(typeChecking: .fast)
    let native = Compiler(configuration: options, module: module)
    let reference = Compiler(configuration: options, parser: SwiftSyntaxParser(), module: module)
    #expect(try snapshot(native.parser.parse(source)) == snapshot(reference.parser.parse(source)))
    for target in [Target.arm64(.linux), .arm64(.macOS)] {
        let a = try native.compile(sources: [source], to: target)
        let b = try reference.compile(sources: [source], to: target)
        #expect(a.bytes == b.bytes)
    }
}

@Test func enumNamespaces() throws {
    try compare([SourceFile(name: "Enum.swift", source: """
        public enum Arithmetic {
            public static func plus(_ a: Int32, by b: Int32) -> Int32 { a + b }
        }
        public func add(_ n: Int32) -> Int32 { Arithmetic.plus(n, by: 2) }
        """)])
}

@Test func wireModelSyntax() throws {
    let source = SourceFile(name: "Wire.swift", source: """
        public struct Model: Codable, Hashable, Sendable {
            public enum Mode: String, Codable, Sendable { case local, remote }
            public var values: [String: [Mode]]
            public init?(wire: JSONValue) {
                guard let key = wire["id"].string else { return nil }
                var result: [String: [Mode]] = [:]
                result[key] = wire["modes"].array?.compactMap(Mode.init(rawValue:)) ?? []
                self.values = result
            }
        }
        extension Model {
            var json: JSONValue { .object(["id": .string("key"), "body": .object([:])]) }
        }
        """)
    let fast = try NativeParser().parse(source)
    let reference = try SwiftSyntaxParser().parse(source)
    #expect(snapshot(fast) == snapshot(reference))
    #expect(fast.functions.first?.result == "Self?")
    #expect(fast.inheritances.count == 2)
    #expect(fast.publicNominals == ["Model", "Model.Mode"])
    #expect(fast.publicFields.map(fast.text) == ["values"])
    #expect(fast.functions.map(\.isPublic) == [true, false])
}

@Test func decoderSyntax() throws {
    let source = SourceFile(name: "Wire.swift", source: """
        public enum Token: String, Codable {
            case idle, running
            public init(from decoder: Decoder) throws {
                let name = try decoder.singleValueContainer().decode(String.self)
                self = Token(rawValue: name) ?? .idle
            }
            public subscript(key: String) -> Bool { key == rawValue }
        }
        """)
    let tree = try NativeParser().parse(source)
    #expect(tree.functions.map(\.isThrowing) == [true, false])
    #expect(try snapshot(tree) == snapshot(SwiftSyntaxParser().parse(source)))
}

@Test func restrictedSyntax() throws {
    let source = SourceFile(name: "Slice.swift", source: """
        private struct Storage {
            private static let initial: Storage = Storage(value: 1)
            fileprivate let value: Int
        }
        private extension Storage {
            var count: Int { value }
        }
        """)
    let tree = try NativeParser().parse(source)
    #expect(tree.restrictions.count == 3)
    #expect(tree.privateNominals == ["Storage"])
    #expect(try snapshot(tree) == snapshot(SwiftSyntaxParser().parse(source)))
}

@Test func filteredControlFlow() throws {
    try compare([SourceFile(name: "Filter.swift", source: """
        enum Route { case local, remote }
        func family(_ n: Int32) -> (code: Int32, route: Route?) {
            if n < 0 { return (n, nil) }
            return (n, .remote)
        }
        public func lookup(_ n: Int32) -> Int32 {
            let result = family(n)
            guard let route = result.route else { return result.0 }
            return route == .remote ? result.code + 1 : 0
        }
        enum Item { case number(Int32), empty }
        struct Filter {
            var enabled = true
            var minimum = 0
            init(_ active: Bool) { enabled = active }
        }
        func scoreItem(_ item: Item) -> Int32 {
            switch item {
            case .number(let value) where value > 0: return value
            case .number(let value): return -value
            case .empty: return 0
            }
        }
        public func filtered(_ count: Int32) -> Int32 {
            let filter = Filter(count > 0)
            var sum: Int32?
            if filter.enabled && filter.minimum == 0 {
                for i in 0..<count where i % 2 == 0 {
                    sum = (sum ?? 0) + scoreItem(.number(i - 5))
                }
            }
            return sum ?? -1
        }
        """)], configuration: .init(typeChecking: .fast))
}

@Test func boundedPairArraySyntax() throws {
    try compare([SourceFile(name: "Cells.swift", source: """
        func select(_ occupied: Int, _ turn: Int) -> Int {
            var free: [(Int, Int)] = []
            for row in 0..<4 {
                for col in 0..<4 where row * 4 + col >= occupied {
                    free.append((row, col))
                }
            }
            guard !free.isEmpty else { return -1 }
            let picked = free[turn % free.count]
            return picked.0 * 4 + picked.1
        }
        """)], configuration: .init(typeChecking: .fast))
}

@Test func tupleAndClosureSyntax() throws {
    let source = SourceFile(name: "Route.swift", source: """
        extension Array where Element == Pair {
            func best() -> Int? {
                compactMap { item in item.score }.max { $0.0 < $1.0 }?.1
            }
            func longest() -> Pair? {
                self.filter(\\.active).max(by: { $0.name.count < $1.name.count })
            }
        }
        struct State {
            var flag: Bool?
            var enabled: Bool {
                get { flag == true }
                set { flag = newValue ? true : nil }
            }
        }
        func route(_ tasks: [Task]) -> (name: String, code: Int?)? {
            let names = tasks.compactMap { task -> String? in
                guard task.active else { return nil }
                return task.name
            }
            for (key, value) in [("name", names)] { consume(key, value) }
            return nil
        }
        """)
    let tree = try NativeParser().parse(source)
    #expect(tree.functions.last?.result == "(name:String,code:Int?)?")
    #expect(try snapshot(tree) == snapshot(SwiftSyntaxParser().parse(source)))
}

/// Optional application corpus. A diagnostic in either parser fails this
/// check even if both happen to reject the same file.
@Test(.enabled(if: ProcessInfo.processInfo.environment["FTLS_DIFFERENTIAL_SOURCES"] != nil))
func applicationSources() throws {
    let folder = try #require(ProcessInfo.processInfo.environment["FTLS_DIFFERENTIAL_SOURCES"])
    let names = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".swift") }.sorted()
    try #require(!names.isEmpty)
    let native = ConditionalParser(os: "Linux", architecture: "arm64", modules: ["Foundation"])
    let reference = ConditionalParser(SwiftSyntaxParser(), os: "Linux", architecture: "arm64", modules: ["Foundation"])
    var matched = 0
    for name in names {
        let file = SourceFile(name: name, source: try String(contentsOfFile: folder + "/" + name, encoding: .utf8))
        do {
            let lhs = try native.parse(file)
            let rhs = try reference.parse(file)
            guard lhs.protocols == rhs.protocols, lhs.rootClasses == rhs.rootClasses else {
                Issue.record("\(name) protocol requirements differ")
                continue
            }
            let a = snapshot(lhs)
            let b = snapshot(rhs)
            if a == b { matched += 1 }
            else {
                let first = zip(a, b).first { $0 != $1 }
                Issue.record("\(name) mismatch \(String(describing: first)), counts \(a.count) and \(b.count)")
            }
        } catch { Issue.record("\(name) \(error)") }
    }
    print("Matched \(matched) of \(names.count) original source files")
}

@Test func protocolDecodingExpressions() throws {
    let file = SourceFile(name: "Protocol.swift", source: #"""
        struct DecoderTest {
            static let path = "prefix"
                + "suffix"
            func decode() throws {
                let name = (try? input.name()) ?? nil
                let words = name.split(whereSeparator: \.isWhitespace)
                let fields = input.compactMapValues(\.string)
                let encoded = fields.mapValues(JSONValue.string)
                let strings = encoded.compactMapValues { $0.string }
                switch words.count {
                case 0: return
                default: output(fields)
                }
            }
        }
        """#)
    let tree = try NativeParser().parse(file)
    #expect(tree.staticProperties.count == 1)
    #expect(snapshot(tree).contains { $0.hasPrefix("tryExpr ") && $0.hasSuffix(" ? 1") })
    #expect(try snapshot(tree) == snapshot(SwiftSyntaxParser().parse(file)))
}

@Test func privateCodingKeys() throws {
    let file = SourceFile(name: "Keys.swift", source: """
        public struct Payload: Codable {
            public var count: Int
            public var hidden: Int = -9
            public var size: Int?
            private enum CodingKeys: String, CodingKey {
                case size = "s"
                case count = "n"
            }
            public init(count: Int, size: Int?) {
                self.count = count
                self.size = size
            }
        }
        """)
    #expect(try snapshot(NativeParser().parse(file)) == snapshot(SwiftSyntaxParser().parse(file)))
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
    let module = NativeModule("Model", runtime: true)
    let native = Compiler(parser: NativeParser(), module: module)
    let reference = Compiler(parser: SwiftSyntaxParser(), module: module)
    let left = try native.compile(source, to: .arm64(.linux))
    let right = try reference.compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func staticArgumentDefaults() throws {
    let sources = [SourceFile(name: "Paths.swift", source: """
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
        """), SourceFile(name: "Use.swift", source: """
        public func readDefault() -> [String] {
            Paths().paths
        }
        public func nameOfDefault() -> String {
            Paths().folder
        }
        """)]
    let module = NativeModule("Model", runtime: true)
    let native = Compiler(parser: NativeParser(), module: module)
    let reference = Compiler(parser: SwiftSyntaxParser(), module: module)
    let left = try native.compile(sources: sources, to: .arm64(.linux))
    let right = try reference.compile(sources: sources, to: .arm64(.linux))
    #expect(left.bytes == right.bytes)
}

@Test func internalStringMethods() throws {
    let inputs = [
        SourceFile(name: "Text.swift", source: """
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
            """),
        SourceFile(name: "Use.swift", source: """
            public func align(_ text: String, _ width: Int) -> String {
                text.aligned(width).aligned(to: width)
            }
            """),
    ]
    let module = NativeModule("TextKit", runtime: true)
    let native = Compiler(configuration: .init(typeChecking: .fast), parser: NativeParser(), module: module)
    let reference = Compiler(configuration: .init(typeChecking: .fast), parser: SwiftSyntaxParser(), module: module)
    let left = try native.compile(sources: inputs, to: .arm64(.linux))
    let right = try reference.compile(sources: inputs, to: .arm64(.linux))
    #expect(left.bytes == right.bytes)
}

@Test func directStringListRecord() throws {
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
        public struct Group: Codable, Equatable {
            public var paths: [String]
            public var label: String
            public var other: [String]
            public init(paths: [String], label: String, other: [String]) {
                self.paths = paths
                self.label = label
                self.other = other
            }
            public var hint: String? {
                if paths.count == other.count { return nil }
                return label
            }
        }
        """
    let module = NativeModule("Collections", runtime: true)
    let native = Compiler(parser: NativeParser(), module: module)
    let reference = Compiler(parser: SwiftSyntaxParser(), module: module)
    let left = try native.compile(source, to: .arm64(.linux))
    let right = try reference.compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func explicitDecoderKeys() throws {
    let source = """
        public struct Row: Codable {
            public var key: String
            public var label: String
            public var items: [String]
            enum CodingKeys: String, CodingKey { case key, label = "name", items = "list" }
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
    let module = NativeModule("Model", runtime: true)
    let native = Compiler(parser: NativeParser(), module: module)
    let reference = Compiler(parser: SwiftSyntaxParser(), module: module)
    let left = try native.compile(source, to: .arm64(.linux))
    let right = try reference.compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func numericScalars() throws {
    try compare([SourceFile(name: "Unicode.swift", source: """
        func render(_ number: UInt32) -> Unicode.Scalar? {
            Unicode.Scalar(number) ?? Unicode.Scalar(0xFFFD)
        }
        public func replaced(_ number: UInt32) -> UInt32 {
            guard let scalar = render(number) else { return 0 }
            return scalar.value
        }
        public func code(_ number: Int) -> UInt32 {
            guard let scalar = Unicode.Scalar(number) else { return 0xFFFFFFFF }
            return scalar.value
        }
        """)], configuration: .init(typeChecking: .fast))
}

@Test func nullableStringRecord() throws {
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
    let module = NativeModule("Model", runtime: true)
    let native = Compiler(parser: NativeParser(), module: module)
    let reference = Compiler(parser: SwiftSyntaxParser(), module: module)
    let left = try native.compile(source, to: .arm64(.linux))
    let right = try reference.compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func scalarViews() throws {
    let source = SourceFile(name: "Views.swift", source: #"""
        func marks(_ text: String) -> String {
            var rendered = ""
            let scalars = Array(text.unicodeScalars)
            for (i, c) in scalars.enumerated() where i != 0 {
                if c.value < 32 {
                    let digits = String(c.value, radix: 16, uppercase: true)
                    rendered += String(repeating: "0", count: 4 - digits.count) + digits
                } else {
                    rendered.unicodeScalars.append(c)
                }
            }
            rendered.unicodeScalars.append(contentsOf: scalars[0..<scalars.count])
            return rendered
        }
        public func all(_ s: String) -> String { marks(s) }
        public func plain(_ s: String) -> Bool {
            s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
        """#)
    let config = Configuration(typeChecking: .fast)
    let module = NativeModule("Views", runtime: true)
    let reference = Compiler(configuration: config, parser: SwiftSyntaxParser(), module: module)
    let native = Compiler(configuration: config, module: module)
    #expect(try snapshot(native.parser.parse(source)) == snapshot(reference.parser.parse(source)))
    for target in [Target.arm64(.linux), .arm64(.macOS)] {
        let a = try native.compile(sources: [source], to: target)
        let b = try reference.compile(sources: [source], to: target)
        #expect(a.bytes == b.bytes)
    }
}

@Test func modifierChoicesAgreeAcrossParsers() throws {
    let schema = WasmModifierInterface(version: 2, module: "Scene", receiver: "Node", entry: "finish",
        methods: [
            .init("Scene", "steel"),
            .init("Materials", "wet", [.init("amount", .float)]),
            .init("Physics", "physical", [.init("mass", .float)]),
        ], floatInputs: ["weight", "rain"])
    for body in [
        "if rain > 0.5 { node.wet(amount: rain) } else { node }",
        "weight > 1 && rain >= 0.5 ? node.steel() : node.physical(mass: weight * 2)",
        """
        let base: Node = node.steel()
        let value = base.physical(mass: weight)
        if rain > 0 { return value.wet(amount: rain) } else { return value }
        """,
    ] {
        let file = SourceFile(name: "Surface.swift", source: """
            import Scene
            import Materials
            import Physics
            func finish(_ node: Node, weight: Float, rain: Float) -> Node {
                \(body)
            }
            """)
        let native = try schema.compile(file)
        let reference = try schema.compile(file, parser: SwiftSyntaxParser())
        #expect(native == reference)
    }
}

@Test func mainActorDeclarationLocations() throws {
    let file = SourceFile(name: "Declarations.swift", source: """
        // π
        @MainActor public struct Panel { public static func width() -> Int { 2 } }
        @MainActor enum Style { case plain }
        struct Preview {}
        @MainActor extension Preview { static func width() -> Int { Panel.width() } }
        @MainActor func read() -> Int { Preview.width() }
        """)
    for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        let tree = try parser.parse(file)
        let locations = tree.mainActorDeclarations
        #expect(locations.count == 4)
        for (location, keyword) in zip(locations, ["struct", "enum", "extension", "func"]) {
            #expect(file.source.utf8.dropFirst(location.attribute).starts(with: "@MainActor".utf8))
            #expect(file.source.utf8.dropFirst(location.declaration).starts(with: keyword.utf8))
        }
        let compiler = Compiler(parser: parser)
        for source in [file.source, "@MainActor struct A {}", "@MainActor enum A { case a }",
                       "@MainActor @MainActor struct A {}", "@MainActor(unsafe) struct A {}",
                       "struct A { @MainActor var x: Int }", "@Observable struct A {}",
                       "func f() -> Int { @MainActor func g() -> Int { 1 }; return g() }"] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source) }
        }
    }
}

@Test func entryDeclarationLocations() throws {
    for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        for declaration in ["struct A", "public enum A"] {
            let prefix = "// π\n"
            let file = SourceFile(name: "A.swift", source: prefix + "@main \(declaration) { static func main() {} }")
            let tree = try parser.parse(file)
            #expect(tree.entryType?.name == "A")
            #expect(tree.entryType?.attribute == prefix.utf8.count)
            do {
                _ = try Compiler(parser: parser).compile(sources: [file])
                Issue.record("emitted an entry type without an entry point")
            } catch let diagnostic as CompilerDiagnostic {
                #expect(diagnostic.message.contains("@main entry point emission"))
            }
        }
        for source in ["@main func f() {}", "@main @main struct A {}", "@main extension A {}",
                       "struct A { @main struct B {} }", "@main struct A {}\n@main enum B {}"] {
            #expect(throws: CompilerDiagnostic.self) {
                try parser.parse(SourceFile(name: "Bad.swift", source: source))
            }
        }
    }
}

@Test func observationDeclarationOffsets() throws {
    let source = """
        import Observation
        // π
        @Observable final class Meter {
            let limit: Int = 9
            var enabled = true
            @ObservationIgnored private var initialAngle: Float = 0
            @ObservationTracked public private(set) var count: Int = 1
            var total: Int { count + limit }
        }
        """
    for input in [source, source.replacingOccurrences(of: "@Obs", with: "@Observation.Obs"),
                  source.replacingOccurrences(of: "@Observable", with: "@MainActor @Observable")] {
        let file = SourceFile(name: "Meter.swift", source: input)
        let tree = try NativeParser().parse(file)
        let reference = try SwiftSyntaxParser().parse(file)
        let markers = tree.observationAttributes
        #expect(markers == reference.observationAttributes)
        #expect(markers.count == 3)
        #expect(markers.map(\.property) == [nil, "initialAngle", "count"])
        for (marker, keyword) in zip(markers, ["class", "var", "var"]) {
            #expect(marker.owner == "Meter")
            #expect(file.source.utf8.dropFirst(marker.offset).starts(with: ("@" + marker.spelling).utf8))
            #expect(file.source.utf8.dropFirst(marker.declaration).starts(with: keyword.utf8))
        }
        #expect(tree.records.isEmpty && tree.functions.isEmpty)
        #expect(reference.records.isEmpty && reference.functions.isEmpty)
        #expect(tree.mainActorDeclarations.count == (input.contains("@MainActor") ? 1 : 0))
    }
}

@Test func observationRefusals() throws {
    let cases = [
        ("@Observable class A {}", "final class"),
        ("@Observable final class A<T> {}", "generic"),
        ("@Observable final class A: B {}", "inheritance"),
        ("@Observable final class A { init() {} }", "init"),
        ("@Observable final class A { lazy var n = 0 }", "lazy"),
        ("@Observable final class A { static var n = 0 }", "static"),
        ("@Observable final class A { @Wrapper var n = 1 }", "Wrapper"),
        ("@Observable final class A { @ObservationTracked @ObservationIgnored var x = true }", "conflicting"),
        ("@Observable final class A { @ObservationTracked let x = 1 }", "stored var"),
        ("@Observable final class A { @ObservationIgnored var n: Float = false }", "compatible scalar"),
        ("@Observable final class A { @ObservationIgnored var n: [Int] = [] }", "[Int]"),
        ("@Observable final class A { var n: Int? = nil }", "Int?"),
        ("@Observable final class A { var item: Model }", "Model"),
        ("@Observable final class A { var n = 0 { didSet {} } }", "observers"),
        ("@Observable final class A { var n: Int { get { 1 } set {} } }", "accessors"),
        ("@Observable final class A { var n: Int }", "literal default"),
        ("@Observable final class A { var _n = 0; var n = 1 }", "collides"),
        ("@Observable final class A { var n = 1; var _n = 0 }", "reserved"),
        ("@Observable final class A { var n: Int? = nil; lazy var later = 1 }", "Int?"),
        ("@Other.Observable final class A {}", "by module"),
        ("struct A { @ObservationIgnored var value = 0 }", "ObservationIgnored"),
        ("@Observable final class A { public init() {} }", "init"),
        ("macro Observable() = #externalMacro(module: \"Local\", type: \"M\")", "macro declarations")
    ]
    for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        for (input, reason) in cases {
            do {
                _ = try parser.parse(SourceFile(name: "A.swift", source: input))
                Issue.record("accepted \(input)")
            } catch let error as CompilerDiagnostic {
                #expect(error.message.contains(reason), "\(input) — \(error)")
            }
        }
    }
}

@Test func observationSpellingCannotEstablishIdentity() throws {
    for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        for prefix in ["", "import Observation\n", "import Observation\nstruct Observable {}\n", "struct Observation {}\n"] {
            for spelling in ["Observable", "Observation.Observable"] {
                let input = prefix + "@\(spelling) final class Meter { var n = 1 }"
                do {
                    _ = try Compiler(parser: parser).compile(input)
                    Issue.record("resolved macro by name")
                } catch let error as CompilerDiagnostic {
                    #expect(error.offset == prefix.utf8.count)
                    #expect(error.message.contains("cannot resolve macro '@\(spelling)' by module"))
                }
            }
        }
    }
}

@Test func compactRecordStringFunctions() throws {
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
    let file = SourceFile(name: "Endpoint.swift", source: source)
    let module = NativeModule("Model", runtime: true)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let left = try native.parse(file)
    let right = try reference.parse(file)
    #expect(snapshot(left) == snapshot(right))
    let a = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func directRecordWithOptionalDouble() throws {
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
        public struct Instrument: Equatable, Sendable {
            public var label: String
            public var sample: Reading?
            public var active: Bool
            public var notes: [String]
            public init(label: String, active: Bool, notes: [String]) {
                self.label = label
                self.active = active
                self.notes = notes
            }
            public var ready: Bool { sample?.live ?? false }
        }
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
            public var active: Bool = false
            public var count: Int = 0
            public init(kind: CatalogKind, versions: VersionList, tested: String) {
                self.kind = kind
                self.versions = versions
                self.tested = tested
            }
            public var id: String { kind.rawValue }
            public var inUse: String? { versions.chosen ?? versions.current }
        }
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        extension CatalogEntry {
            public static func collect(from input: Packet) -> [CatalogEntry]? {
                switch input {
                case .empty: return nil
                case .count: return []
                case .text(let label):
                    let versions: VersionList = VersionList(current: label, history: [label], chosen: nil)
                    return [CatalogEntry(kind: .second, versions: versions, tested: label)]
                }
            }
        }
        public struct Roster: Codable, Equatable, Sendable {
            public var before: [String]
            public var label: String
            public var after: [String]
            public init(before: [String], label: String, after: [String]) {
                self.before = before
                self.label = label
                self.after = after
            }
        }
        public struct Device: Equatable, Sendable {
            public struct Limits: Equatable, Sendable {
                public var i0: Int?
                public var i1: Int?
                public var i2: Int?
                public var i3: Int?
                public var i4: Int?
                public var i5: Int?
                public var i6: Int?
                public var i7: Int?
                public var i8: Int?
                public var i9: Int?
                public var i10: Int?
                public var i11: Int?
                public var i12: Int?
                public var i13: Int?
                public var note: String
                public init(note: String) { self.note = note }
                public static func warning(value x: Int, above y: Int) -> String? {
                    if x > y { return "High" }
                    return nil
                }
            }
            public var name: String
            public var limits: Limits?
            public var members: Roster?
            public var active: Bool
            public init(name: String, active: Bool) {
                self.name = name
                self.active = active
            }
        }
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
        extension Reading {
            public var packet: Packet {
                guard live && !muted && ready && !dirty else { return .empty }
                if sample != nil { return .count(count) }
                return .text("Waiting for an update")
            }
            public init?(packet: Packet) {
                guard case .count(let n) = packet else { return nil }
                self.init(live: n > 0, count: n, sample: -12.5, muted: n < 0, ready: n != 0, dirty: n == 0)
            }
        }
        """#
    let file = SourceFile(name: "Reading.swift", source: source)
    let module = NativeModule("Model", runtime: true)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let left = try native.parse(file)
    let right = try reference.parse(file)
    #expect(snapshot(left) == snapshot(right))
    let a = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func associatedStringLabels() throws {
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let module = NativeModule("Paths", runtime: true)
    let source = """
        enum Route: Hashable {
            case first(String), second(key: String)
            case pair(String, String), left(key: String, String)
            case right(String, value: String), both(key: String, value: String)
        }
        """
    let file = SourceFile(name: "Routes.swift", source: source)
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(snapshot(a) == snapshot(b))
    #expect(a.secondAssociatedLabels.values.sorted() == ["value", "value"])
    let x = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
    let y = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(x == y)
}

@Test func pairEnumCases() throws {
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let module = NativeModule("Pairs", runtime: true)
    for cases in ["empty, some(Fields)", "some(Fields), empty"] {
        let source = """
            enum Choice: Hashable { case \(cases) }
            public struct Fields: Hashable {
                public var name: String
                public var value: String
            }
            """
        let file = SourceFile(name: "Choice.swift", source: source)
        #expect(try snapshot(native.parse(file)) == snapshot(reference.parse(file)))
        let a = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
        let b = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
        #expect(a == b)
    }
}

@Test func recordStringPairWithSplitFlag() throws {
    let source = """
        public struct Fields: Equatable {
            public let text: String
            public init(text: String) { self.text = text }
            public static func parse(_ text: String) -> (left: String, right: String)? {
                let items = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                guard items.count >= 2 else { return nil }
                return (items[0], items[1])
            }
        }
        public func tokens(_ text: String, _ omit: Bool) -> [String] {
            text.split(separator: "-", omittingEmptySubsequences: omit).map(String.init)
        }
        """
    let file = SourceFile(name: "Fields.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    #expect(try snapshot(native.parse(file)) == snapshot(reference.parse(file)))
    let module = NativeModule("Tokens", runtime: true)
    let config = Configuration(typeChecking: .compatible)
    let a = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func storedArrayOfStringLiterals() throws {
    let source = """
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
        public func paths() -> [String] { Rule.paths }
        """
    let file = SourceFile(name: "Rule.swift", source: source)
    let module = NativeModule("Model", runtime: true)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let left = try native.parse(file)
    let right = try reference.parse(file)
    #expect(snapshot(left) == snapshot(right))
    let a = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func storedGeometryConstants() throws {
    let source = """
        import Foundation
        enum Dimensions {
            static let glyph: CGFloat = 16
            static let gap: CGFloat = 8
            static let inset: CGFloat = 12.375
            static let width: Double = 430.5
        }
        """
    let file = SourceFile(name: "Dimensions.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let left = try native.parse(file)
    let right = try reference.parse(file)
    #expect(snapshot(left) == snapshot(right))
    let module = NativeModule("LayoutKit", runtime: true)
    let a = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func storedBooleanRecordConstants() throws {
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
    let file = SourceFile(name: "Options.swift", source: source)
    let module = NativeModule("Model", runtime: true)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let left = try native.parse(file)
    let right = try reference.parse(file)
    #expect(snapshot(left) == snapshot(right))
    let a = try Compiler(parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func labeledClassInitializers() throws {
    let source = """
        public final class Point {
            public let x: Int; public var y: Int
            public init(y: Int, _ x: Int) { self.x = x; self.y = y }
        }
        public final class Pair {
            public var item: Point
            public let limit: Int
            public init(limit: Int, child input: Point) {
                self.limit = limit
                self.item = input
            }
        }
        """
    let file = SourceFile(name: "Pair.swift", source: source)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    for (token, replacement) in [("self.x = x", "self.x = y"), ("self.x = x", "self.y = x"),
                                 ("_ x: Int", "_ y: Int"), ("child input", "_"),
                                 ("self.item = input", ""), ("self.limit = limit", "self.limit = input"),
                                 ("var y", "var x"), ("input: Point", "input: Int"),
                                 ("self.x = x", "self.x = x + 1"), ("limit: Int,", "limit: Int = 1,")] {
        let bad = SourceFile(name: file.name, source: source.replacingOccurrences(of: token, with: replacement))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func isolatedFinalClasses() throws {
    let source = """
        @MainActor public final class Counter {
            public var value: Int
            public init(_ value: Int) { self.value = value }
            public func increment() -> Int { value = value + 1; return value }
        }
        """
    let file = SourceFile(name: "Cells.swift", source: source)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses.first?.mainActor == true)
    #expect(a.rootClasses == b.rootClasses)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    for bad in ["@MainActor " + source, source.replacingOccurrences(of: "@MainActor", with: "@MainActor(unsafe)"),
                source.replacingOccurrences(of: "return value }", with: "return value }\n    deinit {}")] {
        let invalid = SourceFile(name: "Bad.swift", source: bad)
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(invalid) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(invalid) }
    }
}

@Test func storedClassDefaults() throws {
    let source = """
        @MainActor public final class Counts {
            public let first = -9223372036854775808
            public var second: Int = 4
            public let last: Int
            public init(last: Int) { self.last = last }
        }
        public final class Empty {
            public var value = 0
            public init() {}
        }
        """
    let file = SourceFile(name: "Defaults.swift", source: source)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(source, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(source, to: .arm64(.linux))
    #expect(native == reference)
    for (token, replacement) in [("= 4", "= 1 + 1"), ("= 4", "= 9223372036854775808"),
                                 ("= 4", "= false"), ("Int = 4", "Bool = 4"),
                                 ("self.last", "self.first"), ("last: Int\n", "last: Int = 2\n")] {
        let bad = SourceFile(name: file.name, source: source.replacingOccurrences(of: token, with: replacement))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func staticClassInstances() throws {
    let text = """
        @MainActor public final class Handler {
            public static let shared = Handler()
            public var value = 0
            public static let other: Handler = Handler()
            public init() {}
            public func primary() -> Handler { Handler.shared }
        }
        """
    let file = SourceFile(name: "Handler.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.rootClasses.first?.staticInstances == ["shared", "other"])
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
    for (old, new) in [("other:", "shared:"), ("static let", "static var"), ("Handler()", "Other()"),
                       ("Handler()", "Handler(1)"), ("@MainActor ", "")] {
        let bad = SourceFile(name: file.name, source: text.replacingOccurrences(of: old, with: new))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func isolatedStaticStorage() throws {
    let source = """
        public protocol Provider: Sendable { func title() -> String }
        @MainActor public protocol Sink: AnyObject { func notify() }
        @MainActor public protocol Store { func update() }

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
    let file = SourceFile(name: "Hub.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(snapshot(a) == snapshot(b))
    #expect(a.actorNamespaces == b.actorNamespaces)
    #expect(a.actorNamespaceAttributes == b.actorNamespaceAttributes)
    for version in [5, 6] {
        let config = Configuration(typeChecking: .compatible)
        let module = NativeModule("Registry", runtime: true, swiftVersion: version)
        let left = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
        let right = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
        #expect(left == right)
    }
}

@Test func isolatedStaticAssignments() throws {
    let source = """
        public protocol Provider: Sendable { func title() -> String }
        @MainActor public protocol Sink: AnyObject { func notify() }
        @MainActor public protocol Store { func update() }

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
        @MainActor
        public func install(live: any Provider, store: any Store, fallback: (any Provider)? = nil,
                            sink: (any Sink)? = nil, text: String = "") {
            Hub.live = live
            Hub.store = store
            Hub.fallback = fallback
            Hub.sink = sink
            Hub.text = text
        }
        """
    let file = SourceFile(name: "Registry.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(snapshot(a) == snapshot(b))
    let config = Configuration(typeChecking: .compatible)
    let module = NativeModule("Registry", runtime: true, swiftVersion: 5)
    let left = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
    let right = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func asyncProtocolStringDefault() throws {
    let source = """
        public protocol Relay: Sendable {
            func send(_ operation: String, path: String, body: String, token: String) async throws -> String
            func send(_ operation: String, path: String, body: String, metadata: [String: String]) async throws -> String
        }
        public extension Relay {
            func send(_ operation: String, path: String, body: String, metadata: [String: String]) async throws -> String {
                let key = metadata["key"] ?? ""
                let token = "token:" + key.lowercased()
                return try await send(operation, path: path, body: body, token: token)
            }
        }
        """
    let file = SourceFile(name: "Relay.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(snapshot(a) == snapshot(b))
    #expect(a.protocols == b.protocols)
    #expect(a.functions.first?.isAsync == true)
    #expect(b.functions.first?.isAsync == true)
    let config = Configuration(typeChecking: .compatible)
    let module = NativeModule("RelayABI", runtime: true)
    let left = Compiler(configuration: config, parser: native, module: module)
    let right = Compiler(configuration: config, parser: reference, module: module)
    let target = Target.arm64(.linux)
    let object = try left.compile(source, to: target)
    let oracle = try right.compile(source, to: target)
    #expect(object == oracle)
    for effect in ["async", "throws", "async throws(Failure)"] {
        let invalid = source.replacingOccurrences(of: "async throws", with: effect)
        #expect(throws: CompilerDiagnostic.self) { try left.compile(invalid, to: target) }
        #expect(throws: CompilerDiagnostic.self) { try right.compile(invalid, to: target) }
    }
}

@Test func protocolErrorDefaults() throws {
    let source = #"""
        public protocol Inspection {
            func message(of issue: Error) -> String?
            func number(of issue: any Error) -> Int?
        }
        public extension Inspection {
            func message(of problem: Error) -> String? { "Note: \(problem)" }
            func number(of error: Error) -> Int? { Int("\(error)") }
        }
        """#
    let file = SourceFile(name: "Inspection.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(snapshot(a) == snapshot(b))
    #expect(a.protocols == b.protocols)
    let config = Configuration(typeChecking: .compatible)
    let module = NativeModule("Formats", runtime: true)
    let left = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
    let right = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func characterSliceExpressions() throws {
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
        """#
    let file = SourceFile(name: "Token.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    #expect(try snapshot(native.parse(file)) == snapshot(reference.parse(file)))
    let config = Configuration(typeChecking: .compatible)
    let module = NativeModule("Selections", runtime: true)
    let a = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}

@Test func existentialResultAndSingleStringError() throws {
    let text = """
        @MainActor public protocol Loader: AnyObject {
            func fetch(_ names: [String], keys: [String?]) async throws -> any Reply
        }
        @MainActor public protocol Reply: AnyObject {
            var values: [String] { get }
            func length(of index: Int) async throws -> Int
        }
        public enum Issue: Error, Equatable, Sendable {
            case cancelled
            case reason(String)
            case invalid
        }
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
    let file = SourceFile(name: "Loader.swift", source: text)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(snapshot(a) == snapshot(b))
    #expect(a.protocols == b.protocols)
    let module = NativeModule("Transport", runtime: true)
    let config = Configuration(typeChecking: .compatible)
    let left = try Compiler(configuration: config, parser: native, module: module).compile(text, to: .arm64(.linux))
    let right = try Compiler(configuration: config, parser: reference, module: module).compile(text, to: .arm64(.linux))
    #expect(left == right)
    for invalid in ["enum Issue: Error { case failure }", "public enum Issue: Error, Error { case failure }"] {
        let bad = SourceFile(name: file.name, source: invalid)
        #expect(throws: CompilerDiagnostic.self) { try native.parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try reference.parse(bad) }
    }
}

@Test func firstStringDictionaryEntry() throws {
    let source = """
        public func selectedValue(_ map: [String: String], _ label: String) -> String {
            map.first { $0.key.lowercased() == label }?.value ?? ""
        }
        public func selectedKey(_ map: [String: String], _ value: String) -> String {
            let hit = map.first(where: { pair in pair.value == value })
            return hit?.key ?? ""
        }
        """
    let file = SourceFile(name: "Select.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    #expect(try snapshot(native.parse(file)) == snapshot(reference.parse(file)))
    let config = Configuration(typeChecking: .compatible)
    let module = NativeModule("SelectABI", runtime: true)
    let left = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
    let right = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(left == right)
}

@Test func namespaceDictionaryFilter() throws {
    let source = """
        public enum Defaults { public static let empty: [String] = [] }
        public enum Options {
            public static let names = ["title", "subtitle", "key with spaces", "é",]
            public static let prefix = "test."
            public static func select(in input: [String: String], prefix: String) -> [String: String] {
                var output: [String: String] = [:]
                for name in names {
                    if let item = input[prefix + name], !item.isEmpty { output[name] = item }
                }
                return output
            }
        }
        """
    let file = SourceFile(name: "Options.swift", source: source)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    #expect(try snapshot(native.parse(file)) == snapshot(reference.parse(file)))
    let module = NativeModule("Preferences", runtime: true)
    let config = Configuration(typeChecking: .compatible)
    let a = try Compiler(configuration: config, parser: native, module: module).compile(source, to: .arm64(.linux))
    let b = try Compiler(configuration: config, parser: reference, module: module).compile(source, to: .arm64(.linux))
    #expect(a == b)
}


@Test func restrictedClassProperties() throws {
    let text = """
        @MainActor public final class Handler {
            public static let shared = Handler()
            public private(set) var value = 0
            public static let other: Handler = Handler()
            public init() {}
            public func update(_ x: Int) { value = x }
        }
        """
    let file = SourceFile(name: "Handler.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.rootClasses.first?.privateSetters == ["value"])
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
    for (old, new) in [("private(set) var", "private(set) let"), ("private(set)", "private(get)"),
                       ("private(set)", "private"), ("private(set)", "fileprivate(set)")] {
        let bad = SourceFile(name: file.name, source: text.replacingOccurrences(of: old, with: new))
        #expect(throws: CompilerDiagnostic.self) { try NativeParser().parse(bad) }
        #expect(throws: CompilerDiagnostic.self) { try SwiftSyntaxParser().parse(bad) }
    }
}

@Test func classTextStorage() throws {
    let text = """
        @MainActor
        public final class Handler {
            public static let shared = Handler()
            public private(set) var token: String?
            public private(set) var topic = ""
            public var revision = 0
            public var user: String = ""
            public var key: String?
            public init() {}
            public func copy(_ other: Handler) {
                token = other.key
                topic = other.user
                revision = revision + 1
            }
            public func clear() {
                token = nil
                topic = ""
            }
        }
        """
    let file = SourceFile(name: "Handler.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func optionalClassCallback() throws {
    let text = """
        @MainActor
        public final class Handler {
            public var onToken: (() -> Void)?
            public init() {}
            public func notify() {
                onToken?()
                self.onToken?()
            }
        }
        """
    let file = SourceFile(name: "Handler.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func optionalStoredRecord() throws {
    let text = """
        public struct Row: Equatable, Sendable {
            public let key: String
            public let note: String
            public init(key: String, note: String) { self.key = key; self.note = note }
        }
        public final class Holder {
            public var current: Row?
            public var next: Row?
            public init() {}
            public func move() { current = next; next = nil }
        }
        """
    let file = SourceFile(name: "Rows.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func classDeclarationOrder() throws {
    let text = """
        public final class Pair {
            public func total() -> Int { low + high }
            public let low: Int
            public init(_ value: Int) { self.low = value }
            public final func reset() { high = 0 }
            public var high = 7
        }
        """
    let file = SourceFile(name: "Pair.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    #expect(a.functions.map(\.name) == b.functions.map(\.name))
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func storedRecordCallback() throws {
    let text = """
        public struct Place: Sendable, Equatable {
            public let region: String
            public let room: String
            public init(region: String, room: String) { self.region = region; self.room = room }
        }
        @MainActor
        public final class Viewer {
            public var active: Place?
            public var onSelect: ((Place) -> Void)?
            public init() {}
        }
        """
    let file = SourceFile(name: "Viewer.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func storedPrivateRecord() throws {
    let text = """
        public struct Place: Sendable, Equatable {
            public let region: String
            public let room: String
            public init(region: String, room: String) { self.region = region; self.room = room }
        }
        @MainActor
        public final class Viewer {
            public var active: Place?
            public var onSelect: ((Place) -> Void)?
            private var pending: Place?
            public init() {}
            public func stage() { pending = active }
        }
        """
    let file = SourceFile(name: "Viewer.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func observedCallback() throws {
    let text = """
        public struct Place: Sendable, Equatable {
            public let region: String
            public let room: String
            public init(region: String, room: String) { self.region = region; self.room = room }
        }
        @MainActor
        public final class Viewer {
            public var active: Place?
            public var onSelect: ((Place) -> Void)? {
                didSet {
                    if let pending, let onSelect { self.pending = nil; onSelect(pending) }
                }
            }
            private var pending: Place?
            public init() {}
            public func publish() {
                guard let active else { return }
                if let onSelect { onSelect(active) } else { pending = active }
            }
        }
        """
    let file = SourceFile(name: "Viewer.swift", source: text)
    let a = try NativeParser().parse(file)
    let b = try SwiftSyntaxParser().parse(file)
    #expect(a.rootClasses == b.rootClasses)
    #expect(a.classFieldOffsets == b.classFieldOffsets)
    let module = NativeModule("Cells", runtime: true)
    let native = try Compiler(module: module).compile(text, to: .arm64(.linux))
    let reference = try Compiler(parser: SwiftSyntaxParser(), module: module).compile(text, to: .arm64(.linux))
    #expect(native == reference)
}

@Test func storedEnumFromAnotherModule() throws {
    let provider = """
        public struct Door: Codable, Hashable, Sendable {
            public enum Position: String, Codable, Sendable { case open, shut = "closed" }
            public var id: String
            public var state: Position
            public init(id: String, state: Position) { self.id = id; self.state = state }
        }
        """
    let use = """
        import Sensors
        public struct Reading: Equatable, Sendable {
            public let source: String
            public let room: String
            public let state: Door.Position
            public let label: String
            public init(source: String, room: String, state: Door.Position, label: String) {
                self.source = source; self.room = room; self.state = state; self.label = label
            }
        }
        """
    let input = SourceFile(name: "Reading.swift", source: use)
    #expect(try snapshot(NativeParser().parse(input)) == snapshot(SwiftSyntaxParser().parse(input)))
    var results = [[UInt8]]()
    for parser in [NativeParser() as any SourceParser, SwiftSyntaxParser()] {
        let module = NativeModule("Sensors", runtime: true)
        var session = Compiler(parser: parser, module: module).makeSession()
        session.update(SourceFile(name: "Door.swift", source: provider))
        _ = try session.compile(to: .arm64(.linux))
        let interface = session.moduleInterface
        let dependency = try #require(interface)
        let client = NativeModule("Readings", dependencies: [dependency], runtime: true)
        let compiler = Compiler(parser: parser, module: client)
        results.append(try compiler.compile(use, to: .arm64(.linux)))
        let missing = use.replacingOccurrences(of: "import Sensors", with: "")
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(missing, to: .arm64(.linux)) }
    }
    #expect(results.first == results.last)
}

@Test func importedRequiredStringRecord() throws {
    let definition = SourceFile(name: "Ticket.swift", source: """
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
        """)
    let use = SourceFile(name: "Row.swift", source: """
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
        """)
    let module = NativeModule("Tickets", runtime: true)
    var producer = Compiler(module: module).makeSession()
    producer.update(definition)
    _ = try producer.compile(to: .arm64(.linux))
    let interface = producer.moduleInterface
    let rows = NativeModule("Rows", dependencies: [try #require(interface)], runtime: true)
    for (input, context) in [(definition, module), (use, rows)] {
        let a = try NativeParser().parse(input)
        let b = try SwiftSyntaxParser().parse(input)
        #expect(snapshot(a) == snapshot(b))
        let expected = try Compiler(module: context).compile(input.source, to: .arm64(.linux))
        let other = try Compiler(parser: SwiftSyntaxParser(), module: context).compile(input.source, to: .arm64(.linux))
        #expect(expected == other)
    }
}

@Test func isolatedTextForward() throws {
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
    let file = SourceFile(name: "Relay.swift", source: source)
    let imported = SourceFile(name: "Mailbox.swift", source: definition)
    let provider = StockModuleGraph.Action(name: "Facade", output: "Facade.swiftmodule", configuration: "arm64",
                                           target: "aarch64-unknown-linux-gnu", swiftVersion: 6,
                                           sources: [imported.name], moduleInputs: [])
    let kit = StockModuleGraph.Action(name: "Kit", output: "Kit.swiftmodule", configuration: "arm64",
                                      target: "aarch64-unknown-linux-gnu", swiftVersion: 6,
                                      sources: [file.name], moduleInputs: ["Facade.swiftmodule"])
    let graph = StockModuleGraph(consumer: kit, producers: [provider], files: [file, imported])
    let native = NativeParser(), reference = SwiftSyntaxParser()
    let a = try native.parse(file), b = try reference.parse(file)
    #expect(a.textForwards == b.textForwards && a.textForwards.count == 1)
    #expect(snapshot(a) == snapshot(b))
    let module = NativeModule("Kit", runtime: true, stockGraph: graph)
    let left = try Compiler(parser: native, module: module).compile(sources: [file], to: .arm64(.linux))
    let right = try Compiler(parser: reference, module: module).compile(sources: [file], to: .arm64(.linux))
    #expect(left.bytes == right.bytes)
}

@Test func importedPredicateParsing() throws {
    let schema = SourceFile(name: "Packet.swift", source: """
        public struct Packet: Codable, Hashable, Sendable {
            public enum Kind: String, Codable, Sendable { case notice, data, end }
            public var name: String
            public var kind: Kind
            public var messages: [String]
            public var hint: String?
            public var pinned: Bool

            public init(name: String, kind: Kind, messages: [String], hint: String?, pinned: Bool) {
                self.name = name
                self.kind = kind
                self.messages = messages
                self.hint = hint
                self.pinned = pinned
            }
        }
        """)
    let source = SourceFile(name: "Check.swift", source: """
        import StreamCore
        extension Packet {
            var isVisible: Bool {
                switch self.kind {
                case .data: !self.messages.isEmpty && (name.isEmpty || pinned)
                case .notice: !self.name.isEmpty
                case .end: false
                }
            }
        }
        """)
    let native = NativeParser(), reference = SwiftSyntaxParser()
    #expect(try snapshot(native.parse(source)) == snapshot(reference.parse(source)))
    var own = Compiler(parser: native, module: NativeModule("StreamCore", runtime: true)).makeSession()
    own.update(schema)
    _ = try own.compile(to: .arm64(.linux))
    let metadata = own.moduleInterface
    let module = NativeModule("StreamUI", dependencies: [try #require(metadata)], runtime: true)
    let x = try Compiler(parser: native, module: module).compile(sources: [source], to: .arm64(.linux))
    let y = try Compiler(parser: reference, module: module).compile(sources: [source], to: .arm64(.linux))
    #expect(x.bytes == y.bytes)
}
