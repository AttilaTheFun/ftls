import Foundation
import FTLS
import Testing

private let point = """
    public final class Point {
        public let value: Int
        public init(_ value: Int) { self.value = value }
    }
    """
private let box = """
    public final class Box {
        public let item: Point
        public init(_ input: Point) { self.item = input }
    }
    """

@Test func classOwnershipAndEdits() throws {
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    let target = Target.arm64(.linux)
    let input = SourceFile(name: "Point.swift", source: point)
    let owner = SourceFile(name: "Box.swift", source: box)
    session.update(owner)
    session.update(input)
    let check = try session.typeCheck(for: target)
    let original = try session.compile(to: target).bytes
    let api = session.moduleInterface
    let module = try #require(api)
    #expect(module.version == 112)
    #expect(try module.swiftDeclarations().contains("final public class"))
    #expect(try !module.swiftDeclarations().contains("Swift.Sendable"))
    let symbols = try session.definitions()
    let names = try session.declarationNames()
    #expect(check.symbols == symbols)
    #expect(check.declarationNames == names)
    #expect(names == [["Box.item", "Box.init", "Box.deinit"], ["Point.value", "Point.init", "Point.deinit"]])
    var objects: [String: String] = [:]
    try session.emitObjects { file, bytes in objects[file] = String(decoding: bytes, as: UTF8.self) }
    for (i, file) in [owner.name, input.name].enumerated() {
        let object = try #require(objects[file])
        for symbol in symbols[i] { #expect(object.contains(symbol)) }
        for symbol in symbols[1 - i] { #expect(!object.contains(symbol)) }
        #expect(object.contains("swift_allocObject"))
        #expect(object.contains("swift_deallocClassInstance"))
        #expect(object.contains("swift_release") == (i == 0))
        #expect(object.contains("swift_retain") == (i == 0))
    }
    let data = try JSONEncoder().encode(module)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(decoded == module)
    let json = String(decoding: data, as: UTF8.self)
    for invalid in [json.replacingOccurrences(of: "112", with: "111"),
                    json.replacingOccurrences(of: "Int", with: "Missing"),
                    json.replacingOccurrences(of: "value", with: "self"),
                    json.replacingOccurrences(of: "Box", with: "Point")] {
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let renamed = SourceFile(name: owner.name, source: box.replacingOccurrences(of: "item", with: "child"))
    session.update(renamed)
    let edited = try session.compile(to: target).bytes
    #expect(edited != original)
    #expect(try edited == compiler.compile(sources: [renamed, input], to: target).bytes)
    session.update(SourceFile(name: input.name, source: point.replacingOccurrences(of: "Point", with: "Other")))
    do {
        _ = try session.compile(to: target)
        Issue.record("accepted a reference to a removed class")
    } catch let error as CompilerDiagnostic {
        #expect(error.file == owner.name && error.line == 2 && error.message.contains("Point"))
    }
    #expect(session.moduleInterface == nil)
    session.update(owner)
    session.update(input)
    let restored = try session.compile(to: target).bytes
    #expect(restored == original)
}

@Test func classRefusals() throws {
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    for target in [Target.wasm, .arm64(.macOS)] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(point, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(point, to: .arm64(.linux)) }
    for (from, to, line, detail) in [
        ("let value: Int", "var value: Int { didSet {} }", 2, "value"), ("Int", "String", 2, "String"),
        ("class Point", "class UInt32", 1, "UInt32"),
        ("value: Int", "value: Int?", 2, "value"),
        ("public let", "weak var", 2, "weak"),
        ("public init", "deinit", 3, "deinit"),
        ("Int) {", "Int) throws {", 3, "throws"),
        ("_ value:", "_ self:", 3, "self"),
        ("final class", "class", 1, "final"), ("class Point", "class Point: Base", 1, "header"),
        ("public final", "@MainActor(unsafe) public final", 1, "@MainActor"),
        ("_ value: Int", "_ value: Bool", 3, "initializer"),
        ("self.value = value", "self.value = value; work()", 3, "work"),
        ("self.value = value", "self.value = 42", 3, "value"),
        ("value: Int", "self: Int", 2, "self"),
        ("value }\n}", "value }\n    isolated deinit {}\n}", 4, "isolated"),
        ("value }\n}", "value }\n    func test() {}\n}", 4, "func")
    ] {
        let bad = point.replacingOccurrences(of: from, with: to)
        do {
            _ = try compiler.compile(bad, to: .arm64(.linux))
            Issue.record("accepted \(bad)")
        } catch let error as CompilerDiagnostic {
            #expect(error.line == line && error.message.contains(detail), "\(error)")
        }
    }
    for extra in [point, "struct Point {}", "typealias Int = Bool", "public protocol Point {}",
                  "func build() -> Point { Point(value: 2) }", "extension Point { func read() -> Int { value } }"] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(point + "\n" + extra, to: .arm64(.linux)) }
    }
}

@Test func classDeinitializerBodies() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let trace = SourceFile(name: "Point.swift", source: point.replacingOccurrences(of: "let", with: "var"))
    func input(_ member: String) -> SourceFile {
        SourceFile(name: "Box.swift", source: String(box.dropLast()) + "    " + member + "\n}")
    }
    let first = input("deinit { let p: Point = item; p.value = p.value + 1 }")
    let second = input("deinit { let p: Point = self.item; if p.value < 1 { return }; p.value = 0 }")
    var session = compiler.makeSession()
    session.update(trace)
    session.update(first)
    let original = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.exports.isEmpty)
    #expect(try !api.swiftDeclarations().contains("deinit.body"))
    let symbols = try session.definitions()
    #expect(!symbols[0].contains { $0.contains("deinit_") })
    #expect(symbols[1].filter { $0.contains("deinit_Box") }.count == 1)
    var objects: [String: String] = [:]
    try session.emitObjects { file, bytes in objects[file] = String(decoding: bytes, as: UTF8.self) }
    #expect(objects["Box.swift"]?.contains("deinit_Box") == true)
    #expect(objects["Point.swift"]?.contains("deinit_Box") == false)
    session.update(second)
    let changed = try session.compile(to: target)
    #expect(try changed.bytes == compiler.compile(sources: [trace, second], to: target).bytes)
    #expect(original.bytes != changed.bytes)
    for member in ["deinit { throw self }", "deinit { let escaped: Box = self }", "deinit { return 1 }",
                   "deinit async {}", "isolated deinit {}", "deinit { nope() }", "deinit {} deinit {}",
                   "deinit { self.item = Point(1) }", "deinit { self.deinit() }"] {
        session.update(input(member))
        do {
            _ = try session.compile(to: target)
            Issue.record("accepted \(member)")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == "Box.swift" && error.line == 4, "\(error)")
        }
        #expect(session.moduleInterface == nil)
    }
    session.update(input(""))
    let removed = try session.compile(to: target)
    #expect(removed.bytes != original.bytes)
    session.update(first)
    let restored = try session.compile(to: target)
    #expect(restored.bytes == original.bytes)
}

@Test func mutableClassProperties() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let source = point + "\n" + box
    let mutable = source.replacingOccurrences(of: "public let", with: "public var")
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Cells.swift", source: source))
    let initial = try session.compile(to: target)
    let immutable = session.moduleInterface
    session.update(SourceFile(name: "Cells.swift", source: mutable))
    let edited = try session.compile(to: target)
    #expect(try edited.bytes == compiler.compile(sources: [SourceFile(name: "Cells.swift", source: mutable)], to: target).bytes)
    #expect(edited.bytes != initial.bytes)
    let api = session.moduleInterface
    let module = try #require(api)
    #expect(module.version == 114)
    let declarations = try module.swiftDeclarations()
    #expect(declarations.components(separatedBy: "final public var").count == 3)
    let json = String(decoding: try JSONEncoder().encode(module), as: UTF8.self)
    for bad in [json.replacingOccurrences(of: "114", with: "112"),
                json.replacingOccurrences(of: "true", with: "false")] {
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let symbols = try session.definitions().flatMap { $0 }
    let code = String(decoding: edited.bytes, as: UTF8.self)
    for accessor in ["$s5Cells5PointC5valueSiv", "$s5Cells3BoxC4itemAA5PointCv"] {
        for suffix in ["g", "s", "M"] {
            #expect(symbols.contains(accessor + suffix))
            #expect(code.contains(accessor + suffix))
        }
    }
    #expect(code.contains("swift_beginAccess") && code.contains("swift_endAccess"))
    let client = """
        import Cells
        public func replace(_ b: Box, _ p: Point) -> Int {
            b.item = p
            p.value = b.item.value
            return p.value
        }
        """
    let caller = Compiler(module: NativeModule("Access", dependencies: [module], runtime: true))
    let calls = String(decoding: try caller.compile(client, to: target), as: UTF8.self)
    #expect(calls.contains("$s5Cells3BoxC4itemAA5PointCvs"))
    #expect(calls.contains("$s5Cells5PointC5valueSivs"))
    let original = try #require(immutable)
    let fixed = Compiler(module: NativeModule("Access", dependencies: [original], runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try fixed.compile(client, to: target) }
    for (from, to, line) in [("p.value =", "p.value +=", 4), ("b.item =", "b.unknown =", 3),
                             ("b.item = p", "b.item = 1", 3)] {
        do {
            _ = try caller.compile(client.replacingOccurrences(of: from, with: to), to: target)
            Issue.record("accepted \(to)")
        } catch let error as CompilerDiagnostic {
            #expect(error.line == line)
        }
    }
    session.update(SourceFile(name: "Cells.swift", source: source))
    let restored = try session.compile(to: target)
    #expect(restored.bytes == initial.bytes)
}

@Test func finalInstanceMethods() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let input = """
        public final class Point {
            public var value: Int
            public init(_ value: Int) { self.value = value }
            public func write(_ value: Int) { self.value = value }
            public final func read() -> Int { value }
            public func pick(_ other: Point, first: Bool) -> Point {
                if first { return self }
                return other
            }
        }
        """
    var session = compiler.makeSession()
    func file(_ text: String) -> SourceFile { SourceFile(name: "Point.swift", source: text) }
    session.update(file(input))
    let original = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let module = try #require(snapshot)
    #expect(module.version == 115)
    let names = module.exports.map(\.symbol)
    #expect(names == ["$s5Cells5PointC5writeyySiF", "$s5Cells5PointC4readSiyF",
                      "$s5Cells5PointC4pick_5firstA2C_SbtF"])
    let api = try module.swiftDeclarations()
    #expect(api.contains("public final func `read`"))
    #expect(!api.contains("@_silgen_name"))
    let json = String(decoding: try JSONEncoder().encode(module), as: UTF8.self)
    for bad in [json.replacingOccurrences(of: "115", with: "114"),
                json.replacingOccurrences(of: "\"classOwner\":\"Point\"", with: "\"classOwner\":\"Other\""),
                json.replacingOccurrences(of: "readSiyF", with: "readSiyFZ")] {
        let invalid = try JSONDecoder().decode(ModuleInterface.self, from: Data(bad.utf8))
        #expect(throws: CompilerDiagnostic.self) { try invalid.swiftDeclarations() }
    }
    let caller = Compiler(module: NativeModule("Access", dependencies: [module], runtime: true))
    let call = """
        import Cells
        public func check(_ a: Point, _ b: Point) -> Int {
            a.write(1)
            return a.pick(b, first: true).read()
        }
        """
    let object = String(decoding: try caller.compile(call, to: target), as: UTF8.self)
    for name in names { #expect(object.contains(name)) }
    for replacement in ["write(1)", "Point.write(1)", "a.write(true)", "a.write(value: 1)", "a.absent()"] {
        #expect(throws: CompilerDiagnostic.self) {
            try caller.compile(call.replacingOccurrences(of: "a.write(1)", with: replacement), to: target)
        }
    }
    let edit = file(input.replacingOccurrences(of: "{ value }", with: "{ value + 2 }"))
    session.update(edit)
    let changed = try session.compile(to: target)
    #expect(changed.bytes != original.bytes)
    #expect(try changed.bytes == compiler.compile(sources: [edit], to: target).bytes)
    for replacement in ["public static func read()", "public func read() throws", "public func read() async",
                        "public func value()", "public func read(_ i: Int = 0)", "@MainActor public func read()"] {
        session.update(file(input.replacingOccurrences(of: "public final func read()", with: replacement)))
        do {
            _ = try session.compile(to: target)
            Issue.record("accepted \(replacement)")
        } catch let error as CompilerDiagnostic {
            #expect(error.line == 5, "\(error)")
        }
        #expect(session.moduleInterface == nil)
    }
    session.update(file(input))
    let restored = try session.compile(to: target)
    #expect(restored.bytes == original.bytes)
}

@Test func borrowedClassArguments() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(configuration: .init(typeChecking: .compatible), module: NativeModule("Cells", runtime: true))
    let types = SourceFile(name: "Types.swift", source: point + "\n" + box)
    let functions = SourceFile(name: "Helpers.swift", source: """
        public func checked(_ p: Point, _ fail: Bool, _ error: any Error) throws -> Point {
            let first = Box(p)
            if fail { throw error }
            return first.item
        }
        public func chosen(_ box: Box, _ existing: Bool) -> Point {
            guard existing else { return Point(0) }
            return box.item
        }
        """)
    var session = compiler.makeSession()
    session.update(functions)
    session.update(types)
    let initial = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 113)
    #expect(api.exports.map(\.symbol) == ["$s5Cells7checkedyAA5PointCAD_Sbs5Error_ptKF", "$s5Cells6chosenyAA5PointCAA3BoxC_SbtF"])
    let bytes = try JSONEncoder().encode(api)
    let restored = try JSONDecoder().decode(ModuleInterface.self, from: bytes)
    #expect(restored == api)
    #expect(try restored.swiftDeclarations().contains(" throws -> "))
    for (from, to) in [("113", "112"), ("_ptKF", "_ptF"), ("\"throwing\":true", "\"throwing\":false"),
                       ("\"Point\":\"Cells\"", "\"Point\":\"Other\"")] {
        let raw = String(decoding: bytes, as: UTF8.self)
        let changed = raw.replacingOccurrences(of: from, with: to)
        #expect(changed != raw)
        let forged = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try forged.swiftDeclarations() }
    }
    var objects: [String: String] = [:]
    try session.emitObjects { file, bytes in objects[file] = String(decoding: bytes, as: UTF8.self) }
    let code = try #require(objects[functions.name])
    for symbol in ["swift_retain", "swift_release", "swift_willThrow", "$s5Cells3BoxC4itemAA5PointCvg"] {
        #expect(code.contains(symbol))
    }
    let changed = SourceFile(name: functions.name, source: functions.source.replacingOccurrences(of: "Point(0)", with: "Point(42)"))
    session.update(changed)
    let edited = try session.compile(to: target)
    #expect(try edited.bytes == compiler.compile(sources: [changed, types], to: target).bytes)
    #expect(edited.bytes != initial.bytes)
    session.update(SourceFile(name: functions.name, source: functions.source.replacingOccurrences(of: "throws ", with: "")))
    do {
        _ = try session.compile(to: target)
        Issue.record("throw in nonthrowing function")
    } catch let error as CompilerDiagnostic {
        #expect(error.line == 3 && error.message.contains("throw"))
    }
    #expect(session.moduleInterface == nil)
    session.update(functions)
    let recovered = try session.compile(to: target)
    #expect(recovered.bytes == initial.bytes)

    let caller = Compiler(configuration: .init(typeChecking: .compatible),
                          module: NativeModule("API", dependencies: [restored], runtime: true))
    let source = """
        import Cells
        public func fetch(_ box: Box, _ fail: Bool, _ error: any Error) throws -> Point {
            let copy = Box(box.item)
            return try checked(copy.item, fail, error)
        }
        """
    let data = try caller.compile(source, to: target)
    #expect(String(decoding: data, as: UTF8.self).contains("$s3API5fetchy5Cells5PointCAC3BoxC_Sbs5Error_ptKF"))
    for (token, replacement) in [("try checked", "checked"), ("try checked", "try? checked"),
                                 ("copy.item", "copy.missing"), ("copy.item", "copy"),
                                 ("import Cells", ""), ("throw", "rethrow")] {
        let bad = source.replacingOccurrences(of: token, with: replacement)
        #expect(throws: CompilerDiagnostic.self) { try caller.compile(bad, to: target) }
    }
    let sibling = SourceFile(name: "Other.swift", source: "import Cells")
    let missing = SourceFile(name: "Missing.swift", source: "func leak(_ p: Point) -> Point { p }")
    #expect(throws: CompilerDiagnostic.self) { try caller.compile(sources: [sibling, missing], to: target) }
}

@Test func classStorageOrderAndLabels() throws {
    let source = """
        public final class Pair {
            public let left: Int
            public var right: Int
            public init(_ r: Int, left l: Int) {
                self.left = l
                self.right = r
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    func file(_ text: String) -> SourceFile { SourceFile(name: "Pair.swift", source: text) }
    session.update(file(source))
    let original = try session.compile(to: target).bytes
    let interface = session.moduleInterface
    let api = try #require(interface)
    #expect(api.version == 116)
    let names = try session.declarationNames()
    #expect(names == [["Pair.left", "Pair.right", "Pair.right.set", "Pair.right.modify", "Pair.init", "Pair.deinit"]])
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for (key, value) in [("\"field\":1", "\"field\":0"), ("\"field\":1", "\"field\":8"),
                         ("\"field\":0", "\"field\":-1"), ("\"version\":116", "\"version\":115"),
                         ("\"right\"", "\"left\""), ("\"label\":\"left\"", "\"label\":\"self\"")] {
        let changed = json.replacingOccurrences(of: key, with: value)
        try #require(changed != json)
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let flipped = source.replacingOccurrences(of: "left = l", with: "left = r")
        .replacingOccurrences(of: "right = r", with: "right = l")
    session.update(file(flipped))
    let edited = try session.compile(to: target).bytes
    #expect(edited != original)
    #expect(try edited == compiler.compile(sources: [file(flipped)], to: target).bytes)
    let use = "public func make() -> Pair { Pair(2, left: 1) }"
    _ = try compiler.compile(source + "\n" + use, to: target)
    for wrong in ["Pair(2, 1)", "Pair(2, l: 1)", "Pair(left: 1, 2)", "Pair(1)"] {
        let bad = source + "\n" + use.replacingOccurrences(of: "Pair(2, left: 1)", with: wrong)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
    let method = "\n    public func right() -> Int { 0 }\n}"
    let clash = String(source.dropLast()) + method
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(clash, to: target) }
}

private let isolatedCounter = """
    @MainActor public final class Counter {
        public let start: Int
        public var value: Int
        public init(start: Int, value: Int) { self.start = start; self.value = value }
        public func increment() -> Int { value = value + 1; return value }
    }
    """

@Test func isolatedClassBoundaries() throws {
    let target = Target.arm64(.linux)
    let provider = Compiler(module: NativeModule("Cells", runtime: true))
    var session = provider.makeSession()
    let cells = SourceFile(name: "Cells.swift", source: isolatedCounter)
    session.update(cells)
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 117)
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for invalid in [json.replacingOccurrences(of: "\"version\":117", with: "\"version\":116"),
                    json.replacingOccurrences(of: "\"mainActor\":true", with: "\"mainActor\":false")] {
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: Data(json.utf8))
    #expect(try decoded.swiftDeclarations().contains("@_Concurrency.MainActor final public class"))
    #expect(try decoded.swiftDeclarations().contains("extension `Counter` : Swift.Sendable {}"))
    let client = Compiler(module: NativeModule("Access", dependencies: [decoded], runtime: true))
    let read = "public func read(_ p: Counter) -> Int { p.start }"
    _ = try provider.compile(sources: [cells, SourceFile(name: "Use.swift", source: read)], to: target)
    for source in [
        "public func make() -> Counter { Counter(start: 0, value: 1) }",
        "public func get(_ p: Counter) -> Int { p.value }",
        "public func set(_ p: Counter) -> Int { p.value = 1; return 0 }",
        "public func run(_ p: Counter) -> Int { p.increment() }", read
    ] {
        for imported in [false, true] where imported || source != read {
            let compiler = imported ? client : provider
            do {
                _ = try compiler.compile((imported ? "import Cells" : isolatedCounter) + "\n" + source, to: target)
                Issue.record("accepted \(source), imported: \(imported)")
            } catch let error as CompilerDiagnostic {
                #expect(error.message.contains("@MainActor"), "\(error)")
            }
        }
    }
    let ext = "import Cells\nextension Counter { func bypass() -> Int { 1 } }"
    #expect(throws: CompilerDiagnostic.self) { try client.compile(ext, to: target) }
    for bad in ["@MainActor " + isolatedCounter, "typealias MainActor = Int\n" + isolatedCounter,
                isolatedCounter.replacingOccurrences(of: "return value }", with: "return value }\n    deinit {}")] {
        #expect(throws: CompilerDiagnostic.self) { try provider.compile(bad, to: target) }
    }
}

@Test func shadowedClassIsolation() throws {
    let target = Target.arm64(.linux)
    var session = Compiler(module: NativeModule("Aliases", runtime: true)).makeSession()
    let source = "public enum MainActor { public static func number() -> Int { 3 } }"
    session.update(SourceFile(name: "Aliases.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let module = try #require(snapshot)
    let client = Compiler(module: NativeModule("Cells", dependencies: [module], runtime: true))
    _ = try client.compile(isolatedCounter, to: target)
    do {
        _ = try client.compile("import Aliases\n" + isolatedCounter, to: target)
        Issue.record("accepted a shadowed attribute")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("shadowed @MainActor"))
    }
    let shared = "@MainActor public final class Shared { public static var shared = Shared() }"
    do {
        _ = try client.compile(shared, to: target)
        Issue.record("accepted mutable static class storage")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("expected 'let'"))
    }
}

@Test func isolatedStoredReferences() throws {
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let target = Target.arm64(.linux)
    let types = point + "\n" + isolatedCounter + "\n" + """
        @MainActor public final class Box {
            public let plain: Point
            public let other: Counter
            public init(_ plain: Point, _ other: Counter) { self.plain = plain; self.other = other }
            public func update() -> Int { other.increment() }
        }
        """ + "\n"
    _ = try compiler.compile(types + "public func read(_ b: Box) -> Counter { b.other }", to: target)
    for body in ["b.plain.value", "b.other.value", "b.other.increment()", "b.update()"] {
        let source = types + "public func read(_ b: Box) -> Int { \(body) }"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: target) }
    }
}

@Test func addingClassIsolationInvalidatesClient() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    let plain = SourceFile(name: "Class.swift", source: isolatedCounter.replacingOccurrences(of: "@MainActor ", with: ""))
    session.update(plain)
    session.update(SourceFile(name: "Use.swift", source: "public func read(_ p: Counter) -> Int { p.value }"))
    _ = try session.typeCheck(for: target)
    let bytes = try session.compile(to: target).bytes
    session.update(SourceFile(name: plain.name, source: isolatedCounter))
    #expect(throws: CompilerDiagnostic.self) { try session.typeCheck(for: target) }
    #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    session.update(plain)
    let restored = try session.compile(to: target).bytes
    #expect(restored == bytes)
}

@Test func defaultStoredClassFields() throws {
    let source = """
        public final class Point {
            public let floor = -9223372036854775808
            public var value: Int = 17
            public init() {}
        }
        """
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let target = Target.arm64(.linux)
    var session = compiler.makeSession()
    func file(_ text: String) -> SourceFile { SourceFile(name: "Point.swift", source: text) }
    session.update(file(source))
    let original = try session.compile(to: target).bytes
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 119)
    #expect(try api.swiftDeclarations().contains("public init()"))
    let symbols = try session.definitions().flatMap { $0 }
    #expect(symbols.contains("$s5Cells5PointCACycfC"))
    #expect(symbols.contains("$s5Cells5PointC5floorSivpfi"))
    #expect(symbols.contains("$s5Cells5PointC5valueSivpfi"))
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(decoded == api)
    let use = Compiler(module: NativeModule("Use", dependencies: [decoded], runtime: true))
    _ = try use.compile("import Cells\npublic func make() -> Point { Point() }", to: target)
    #expect(throws: CompilerDiagnostic.self) {
        try use.compile("import Cells\npublic func make() -> Point { Point(1) }", to: target)
    }
    let json = String(decoding: data, as: UTF8.self)
    for invalid in [json.replacingOccurrences(of: "\"version\":119", with: "\"version\":117"),
                    json.replacingOccurrences(of: "\"initializer\":[]", with: "\"initializer\":[{\"label\":\"_\",\"field\":0}]")] {
        try #require(invalid != json)
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(invalid.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let edited = source.replacingOccurrences(of: "= 17", with: "= -23")
    session.update(file(edited))
    let changed = try session.compile(to: target).bytes
    #expect(changed != original)
    #expect(try changed == compiler.compile(sources: [file(edited)], to: target).bytes)
    for bad in ["", "= 1 + 2", "= 9223372036854775808", "= -9223372036854775809", "= f()", "= false"] {
        session.update(file(source.replacingOccurrences(of: "= 17", with: bad)))
        #expect(throws: CompilerDiagnostic.self) { try session.compile(to: target) }
    }
    session.update(file(source))
    let restored = try session.compile(to: target).bytes
    #expect(restored == original)
}

@Test func isolatedStaticClassInstances() throws {
    let source = """
        @MainActor public final class Handler {
            public static let shared = Handler()
            public static let second: Handler = Handler()
            public var value = 0
            public init() {}
            public func current() -> Handler { Handler.shared }
        }
        """
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Handler.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 120)
    let symbols = try session.definitions().flatMap { $0 }
    #expect(symbols.contains("$s5Cells7HandlerC6sharedACvgZ"))
    #expect(symbols.contains("$s5Cells7HandlerC6sharedACvau"))
    #expect(try api.swiftDeclarations().contains("public static let " + "`shared`: `Handler`"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for changed in [json.replacingOccurrences(of: "\"version\":120", with: "\"version\":119"),
                    json.replacingOccurrences(of: "\"second\"", with: "\"shared\""),
                    json.replacingOccurrences(of: "\"mainActor\":true", with: "\"mainActor\":null")] {
        try #require(changed != json)
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let client = Compiler(module: NativeModule("Access", dependencies: [api], runtime: true))
    for name in ["Handler.shared", ".shared"] {
        let getter = "public func bad() -> Handler { \(name) }"
        for imported in [true, false] {
            do {
                let driver = imported ? client : compiler
                _ = try driver.compile((imported ? "import Cells" : source) + "\n" + getter, to: target)
                Issue.record("nonisolated read of \(name)")
            } catch let error as CompilerDiagnostic {
                #expect(error.message.contains("@MainActor"), "\(error)")
            }
        }
    }
    for wrong in ["public static var shared = Handler()", "public static let shared = Other()",
                  "public static let shared = Handler(1)", "public static let shared = Handler.shared",
                  "public static let shared: Int = Handler()"] {
        let bad = source.replacingOccurrences(of: "public static let shared = Handler()", with: wrong)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
    let plain = source.replacingOccurrences(of: "@MainActor ", with: "")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(plain, to: target) }
}

@Test func privateClassSetters() throws {
    let source = """
        public final class Meter {
            public private(set) var value = 1
            public var visible = 2
            public private(set) var last = 3
            public init() {}
            public func set(_ other: Meter, _ n: Int) {
                last = value
                self.value = n
                other.value = n
            }
        }
        """
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Meter.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 123)
    #expect(try api.swiftDeclarations().contains("@_hasStorage final public var `value`: Swift.Int { get }"))
    let symbols = try session.definitions().flatMap { $0 }
    #expect(symbols.contains("$s5Cells5MeterC5valueSivg"))
    #expect(!symbols.contains("$s5Cells5MeterC5valueSivs"))
    #expect(!symbols.contains("$s5Cells5MeterC4lastSivM"))
    #expect(symbols.contains("$s5Cells5MeterC7visibleSivs"))
    let json = String(decoding: try JSONEncoder().encode(api), as: UTF8.self)
    for changed in [json.replacingOccurrences(of: "\"version\":123", with: "\"version\":120"),
                    json.replacingOccurrences(of: "[\"value\",\"last\"]", with: "[\"value\",\"value\"]"),
                    json.replacingOccurrences(of: "[\"value\",\"last\"]", with: "[\"missing\"]")] {
        try #require(changed != json)
        let bad = try JSONDecoder().decode(ModuleInterface.self, from: Data(changed.utf8))
        #expect(throws: CompilerDiagnostic.self) { try bad.swiftDeclarations() }
    }
    let client = Compiler(module: NativeModule("Access", dependencies: [api], runtime: true))
    let outside = "public func update(_ m: Meter) -> Int { m.value = 8; return m.value }"
    for imported in [false, true] {
        let code = (imported ? "import Cells" : source) + "\n" + outside
        let driver = imported ? client : compiler
        do {
            _ = try driver.compile(code, to: target)
            Issue.record("accepted an external private setter call")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains("private"), "\(error)")
        }
        _ = try driver.compile(code.replacingOccurrences(of: "m.value", with: "m.visible"), to: target)
    }
    let isolated = "@MainActor " + source + "\npublic func read(_ m: Meter) -> Int { m.value }"
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(isolated, to: target) }
}

@Test func storedClassText() throws {
    let text = """
        public final class Note {
            public private(set) var token: String?
            public var topic = ""
            public var key: String?
            public init() {}
            public func reset() { topic = ""; token = nil }
            public func refresh(_ other: Note) { token = other.key; topic = other.topic }
        }
        """
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Note.swift", source: text))
    let target = Target.arm64(.linux)
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 124)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("@_hasStorage final public var `token`: Swift.String? { get }"))
    let symbols = try session.definitions().flatMap { $0 }
    #expect(symbols.contains("$s5Cells4NoteC5tokenSSSgvg"))
    #expect(!symbols.contains("$s5Cells4NoteC5tokenSSSgvs"))
    #expect(symbols.contains("$s5Cells4NoteC5topicSSvs"))
    let client = Compiler(module: NativeModule("Access", dependencies: [api], runtime: true))
    let source = "import Cells\npublic func apply(_ n: Note) -> Int { n.key = n.token; return 1 }"
    _ = try client.compile(source, to: target)
    #expect(throws: CompilerDiagnostic.self) {
        try client.compile(source.replacingOccurrences(of: "n.key =", with: "n.token ="), to: target)
    }
    for field in ["let key: String?", "var key: String", "var key = \"text\"", "var key: Int = \"\"",
                  "var key: String? = 0", "var key: String??", "var key: String = 0"] {
        let bad = "public final class Note { public " + field + "; public init() {} }"
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
}

@Test func classStringParameters() throws {
    let text = """
        public final class Store {
            public var name = ""
            public init() {}
            public func write(_ first: String, _ second: String, _ third: String, _ fourth: String) {
                name = fourth
            }
        }
        """
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Store.swift", source: text))
    let target = Target.arm64(.linux)
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 126)
    _ = try api.swiftDeclarations()
    for params in ["_ fourth: String, _ fifth: String", "_ n: Int, _ fourth: String"] {
        let spill = text.replacingOccurrences(of: "_ fourth: String", with: params)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(spill, to: target) }
    }
}

@Test func storedClassCallbacks() throws {
    let source = """
        @MainActor
        public final class Handler {
            public var onToken: (() -> Void)?
            public init() {}
            public func notify() { onToken?() }
        }
        """
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Handler.swift", source: source))
    let target = Target.arm64(.linux)
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 127)
    let declarations = try api.swiftDeclarations()
    #expect(declarations.contains("(() -> Swift.Void)?"))
    let symbols = try session.definitions().flatMap { $0 }
    #expect(symbols.contains("$s5Cells7HandlerC7onTokenyycSgvg"))
    #expect(symbols.contains("$s5Cells7HandlerC7onTokenyycSgvs"))
    let client = Compiler(module: NativeModule("Access", dependencies: [api], runtime: true))
    let call = """
        public final class Listener {
            public var count = 0
            public init() {}
            public func notify(_ item: Handler) { item.onToken?() }
        }
        """
    _ = try client.compile("import Cells\n@MainActor " + call, to: target)
    #expect(throws: CompilerDiagnostic.self) { try client.compile("import Cells\n" + call, to: target) }
    for substitution in ["(Int) -> Void", "() throws -> Void", "() async -> Void", "() -> Int"] {
        let wrong = source.replacingOccurrences(of: "() -> Void", with: substitution)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(wrong, to: target) }
    }
    for bad in ["onToken?(1)", "onToken()", "let x = onToken?()", "let onToken = 1; onToken?()"] {
        let text = source.replacingOccurrences(of: "onToken?()", with: bad)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(text, to: target) }
    }
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile("public typealias Void = Int\n" + source, to: target)
    }
}

@Test func optionalRecordClassStorage() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let source = """
        public struct Row: Equatable, Sendable {
            public let key: String
            public let note: String
            public init(key: String, note: String) { self.key = key; self.note = note }
        }
        """
    let handler = """
        public final class Holder {
            public var current: Row?
            public var next: Row?
            public init() {}
            public func move() { current = next; next = nil }
        }
        """
    var session = compiler.makeSession()
    session.update(.init(name: "Holder.swift", source: handler))
    session.update(.init(name: "Later.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 129)
    let decls = try api.swiftDeclarations()
    #expect(decls.contains("`current`: `Row`?"))
    for text in [handler, handler.replacingOccurrences(of: "Row?", with: "Int?"),
                 source + "\n" + handler.replacingOccurrences(of: "var current", with: "let current"),
                 source.replacingOccurrences(of: "note: String", with: "note: Int") + "\n" + handler] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(text, to: target) }
    }
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(try decoded.swiftDeclarations() == decls)
    let json = String(decoding: data, as: UTF8.self)
    for modified in [json.replacingOccurrences(of: "\"version\":129", with: "\"version\":127"),
                     json.replacingOccurrences(of: "Row?", with: "Missing?")] {
        #expect(modified != json)
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ModuleInterface.self, from: Data(modified.utf8)).swiftDeclarations()
        }
    }
}

@Test func classMemberOrder() throws {
    let parts = [
        "public let low: Int",
        "public func total() -> Int { low + high }",
        "public var high = 7",
        "public init(_ value: Int) { self.low = value }",
        "public final func reset() { high = 0 }",
    ]
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    func body(_ order: [Int]) -> String {
        "public final class Pair {\n" + order.map { parts[$0] }.joined(separator: "\n") + "\n}"
    }
    var expected: String?
    for order in [[0, 2, 3, 1, 4], [1, 0, 2, 3, 4], [0, 1, 2, 4, 3], [3, 1, 0, 4, 2]] {
        var session = compiler.makeSession()
        session.update(SourceFile(name: "Pair.swift", source: body(order)))
        _ = try session.compile(to: target)
        let snapshot = session.moduleInterface
        let api = try #require(snapshot)
        let declarations = try api.swiftDeclarations()
        if let expected { #expect(expected == declarations) }
        expected = declarations
    }
    for order in [[0, 1, 2, 4], [3, 0, 1, 2, 3], [0, 3, 1, 2, 0], [1, 0, 3, 2, 1]] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(body(order), to: target) }
    }
}

@Test func recordCallbackStorage() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let source = """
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
    var session = compiler.makeSession()
    session.update(.init(name: "Viewer.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 132)
    let decls = try api.swiftDeclarations()
    #expect(decls.contains("((`Place`) -> Swift.Void)?"))
    let symbols = try session.definitions().flatMap { $0 }
    #expect(symbols.contains("$s5Cells6ViewerC8onSelectyAA5PlaceVcSgvg"))
    #expect(symbols.contains("$s5Cells6ViewerC8onSelectyAA5PlaceVcSgvs"))
    let data = try JSONEncoder().encode(api)
    let decoded = try JSONDecoder().decode(ModuleInterface.self, from: data)
    #expect(try decoded.swiftDeclarations() == decls)
    for argument in ["String", "Missing", "Viewer", "Place?", "Place, Place", "Int", "inout Place"] {
        let bad = source.replacingOccurrences(of: "((Place)", with: "((" + argument + ")")
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
    let wrong = source.replacingOccurrences(of: "public init() {}", with:
        "public init() {}\n    public func test() { onSelect?() }")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(wrong, to: target) }
}

@Test func privateRecordStorage() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let source = """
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
            public func dismiss() { active = pending; pending = nil }
        }
        """
    var session = compiler.makeSession()
    session.update(.init(name: "Viewer.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 134)
    let definitions = try session.definitions().flatMap { $0 }
    #expect(!definitions.contains { $0.hasPrefix("_ftls_private_") })
    let decls = try api.swiftDeclarations()
    #expect(decls.contains("final private var `pending`: `Place`?"))
    let outsider = """
        @MainActor public final class Outside {
            public let viewer: Viewer
            public init(_ viewer: Viewer) { self.viewer = viewer }
            public func update() { viewer.pending = nil }
        }
        """
    let client = Compiler(module: NativeModule("Access", dependencies: [api], runtime: true))
    for body in ["viewer.pending = nil", "viewer.active = viewer.pending"] {
        let wrong = outsider.replacingOccurrences(of: "viewer.pending = nil", with: body)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source + "\n" + wrong, to: target) }
        #expect(throws: CompilerDiagnostic.self) { try client.compile("import Cells\n" + wrong, to: target) }
    }
    for bad in ["private let", "private(set) var", "private private(set) var"] {
        let wrong = source.replacingOccurrences(of: "private var", with: bad)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(wrong, to: target) }
    }
}

@Test func observedRecordCallback() throws {
    let target = Target.arm64(.linux)
    let compiler = Compiler(module: NativeModule("Cells", runtime: true))
    let source = """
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
    var session = compiler.makeSession()
    session.update(.init(name: "Viewer.swift", source: source))
    _ = try session.compile(to: target)
    let snapshot = session.moduleInterface
    let api = try #require(snapshot)
    #expect(api.version == 135)
    let decls = try api.swiftDeclarations()
    #expect(decls.contains("@_hasStorage final public var `onSelect`: ((`Place`) -> Swift.Void)? { get set }"))
    #expect(!decls.contains("didSet.body"))
    for syntax in ["willSet", "didSet(previous)", "didSet {} didSet"] {
        let bad = source.replacingOccurrences(of: "didSet", with: syntax)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(bad, to: target) }
    }
    for call in ["onSelect()", "onSelect(0)", "onSelect(oldValue)", "onSelect(value: pending)"] {
        let wrong = source.replacingOccurrences(of: "onSelect(pending)", with: call)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(wrong, to: target) }
    }
}
