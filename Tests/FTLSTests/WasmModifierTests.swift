import FTLS
import Testing

private let surface = WasmModifierInterface(version: 3, module: "Scene", receiver: "Model", entry: "finish",
    methods: [
        .init("Materials", "metallic"),
        .init("Materials", "dirty", [.init("amount", .float, hasDefault: true)]),
        .init("Materials", "wet"),
        .init("Physics", "physical", [.init("mass", .float), .init("friction", .float, hasDefault: true)]),
        .init("Physics", "pieces", [.init("count", .int)]),
    ])

private func chain(_ value: String) -> SourceFile {
    SourceFile(name: "Model.swift", source: """
        import Scene
        import Materials
        import Physics
        func finish(_ item: Model) -> Model { \(value) }
        """)
}

@Test func literalChainsSpecializeWithoutSourceChanges() throws {
    let value = "item.metallic().dirty().wet().physical(mass: 100)"
    let expected = try surface.compile(chain(value))
    #expect(expected.starts(with: [0, 97, 115, 109]))
    #expect(try surface.compile(chain("return " + value)) == expected)
    #expect(try surface.compile(chain(value + ".pieces(count: 7)")) != expected)
    #expect(try surface.compile(chain("item.dirty(amount: -0.5)")) != expected)
    #expect(try surface.compile(chain("item")) != expected)
}

@Test func modifierDiagnostics() throws {
    for value in [
        "other.metallic()", "item.unknown()", "item.metallic(amount: 1)",
        "item.physical()", "item.physical(100)", "item.physical(mass: 0, mass: 1)",
        "item.physical(friction: 0.2, mass: 100)", "item.physical(mass: 1 + 2)",
        "item.pieces(count: 0.5)", "item.pieces(count: 2147483648)",
        "item" + String(repeating: ".wet()", count: 65),
    ] {
        #expect(throws: CompilerDiagnostic.self) { try surface.compile(chain(value)) }
    }
    for source in [
        chain("item.metallic()").source + "\npublic protocol P { func f() }",
        "import Scene\nfunc finish(_ item: Model) -> Model { item.metallic() }",
        "import Scene\nfunc finish(_ item: Model) -> Other { item }",
        "import Scene\nfunc finish(item: Model) -> Model { item }",
        "import Scene\nfunc finish(_ item: Model) throws -> Model { item }",
        "import Scene\nimport Unknown\nfunc finish(_ item: Model) -> Model { item }",
    ] {
        #expect(throws: CompilerDiagnostic.self) {
            try surface.compile(SourceFile(name: "Bad.swift", source: source))
        }
    }
}

@Test func snapshotParametersAreNamedAndTyped() throws {
    let dynamic = WasmModifierInterface(version: 4, module: "Scene", receiver: "Model", entry: "finish",
        methods: surface.methods, floatInputs: ["weight", "weathering"])
    func input(_ args: String, _ mass: String) -> SourceFile {
        SourceFile(name: "Editor.swift", source: """
            import Scene
            import Physics
            import Materials
            func finish(_ item: Model, \(args)) -> Model {
                item.dirty(amount: weathering).physical(mass: \(mass))
            }
            """)
    }
    let labels = "weight: Float, weathering: Float"
    let bytes = try dynamic.compile(input(labels, "weight * 0.65"))
    #expect(try dynamic.compile(input("weight w: Float, weathering: Float", "w * 0.65")) == bytes)
    for invalid in [
        input("weathering: Float, weight: Float", "weight"),
        input("weight: Double, weathering: Float", "weight"),
        input("weight: Float, weathering weight: Float", "weight"),
        input("weight: Float", "weight"),
        input(labels, "self.weight"), input(labels, "item.weight"),
        input(labels, "missing"), input(labels, "weight > 1"),
    ] {
        #expect(throws: CompilerDiagnostic.self) { try dynamic.compile(invalid) }
    }
    #expect(throws: CompilerDiagnostic.self) { try surface.compile(input(labels, "weight")) }
}

@Test func chooseModifierTableFromSnapshot() throws {
    let schema = WasmModifierInterface(version: 5, module: "Scene", receiver: "Model", entry: "finish",
        methods: surface.methods, floatInputs: ["humidity"])
    func compile(_ expression: String) throws -> [UInt8] {
        try schema.compile(SourceFile(name: "Surface.swift", source: """
            import Scene
            import Materials
            func finish(_ item: Model, humidity: Float) -> Model {
                \(expression)
            }
            """))
    }
    let bytes = try compile("if humidity > 0.5 { item.wet() } else { item }")
    #expect(try compile("humidity > 0.5 ? item.wet() : item") == bytes)
    #expect(try compile("if humidity > 0.5 { return item.wet() } else { return item }") == bytes)
    let half = String(repeating: ".wet()", count: 24)
    let full = "let a = item\(half); let b: Model = a\(half); return humidity > 0.5 ? b" +
        String(repeating: ".wet()", count: 16)
    _ = try compile(full + " : b")
    #expect(try compile("let a = item; return humidity > 0.5 ? a.wet() : a") == bytes)
    for invalid in [
        "if humidity { item.wet() } else { item }",
        "if humidity > 0.5 { item.wet() }",
        "if humidity > 0.5 { return item.wet() } else { item }",
        "if humidity > 0.5 { item.wet() } else { return }",
        "if humidity > 0.5 { item.wet() } else { item.wet(); item }",
        "humidity > 0.5 ? item.wet() : other",
        "humidity > 0.5 ? item.unknown() : item",
        full + ".wet() : b",
        "let a = item.wet(); return item",
        "let a = item; a.wet()",
        "let a = item; if humidity > 0.5 { a } else { a.wet() }",
        "let a: Float = item; return a",
        "let humidity = item; return humidity",
        "var a = item; return a",
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compile(invalid) }
    }
}

@Test func decodeModifierMemory() throws {
    typealias Failure = WasmModifierInterface.DecodeError
    func decode(_ records: [UInt32], count: UInt32 = 1, version: UInt32 = 3) throws -> [WasmModifierInterface.Command] {
        // Exercise unaligned input, including a shorter copied prefix.
        let bytes = [UInt8(0)] + records.flatMap { word in
            withUnsafeBytes(of: word.littleEndian) { Array($0) }
        }
        return try bytes.withUnsafeBytes {
            try surface.decode(header: UInt64(version) << 32 | UInt64(count),
                               memory: UnsafeRawBufferPointer(rebasing: $0.dropFirst()))
        }
    }
    let mass: [UInt32] = [4, 1, Float(0.75).bitPattern, 0, 0, 0, 0, 0]
    let pieces: [UInt32] = [5, 1, 0x8000_0000, 0, 0, 0, 0, 0]
    let both = try decode(mass + pieces, count: 2)
    #expect(both.map(\.method.name) == ["physical", "pieces"])
    #expect(both[0]["mass"] == .float(0.75))
    #expect(both[0]["friction"] == nil)
    #expect(both[1]["count"] == .int(.min))
    #expect(try decode(mass + pieces).count == 1)
    #expect(try decode([], count: 0).isEmpty)
    #expect(try decode(Array(repeating: mass, count: 64).flatMap { $0 }, count: 64).count == 64)
    #expect(throws: Failure.wrongVersion(4)) { try decode(mass, version: 4) }
    #expect(throws: Failure.invalidCount(.max)) { try decode([], count: .max) }
    #expect(throws: Failure.truncated) { try decode(mass, count: 2) }
    for slot in [UInt32(0), .max] {
        #expect(throws: Failure.unknownMethod(operation: 1)) {
            try decode(mass + [slot, 0, 0, 0, 0, 0, 0, 0], count: 2)
        }
    }
    #expect(throws: Failure.invalidMask(operation: 0)) { try decode([4, 5, 0, 0, 0, 0, 0, 0]) }
    #expect(throws: Failure.missingArgument(operation: 0, label: "mass")) {
        try decode([4, 2, 0, 0, 0, 0, 0, 0])
    }
    #expect(throws: Failure.nonfinite(operation: 0, label: "mass")) {
        try decode([4, 1, Float.nan.bitPattern, 0, 0, 0, 0, 0])
    }
}

@Test func modifierArgumentCapacityAndOwnership() throws {
    typealias Schema = WasmModifierInterface
    func schema(_ count: Int) -> Schema {
        let fields = (0..<count).map { Schema.Parameter("f\($0)", .int, hasDefault: true) }
        return Schema(version: 1, module: "Scene", receiver: "Node", entry: "finish",
                      methods: [.init("Scene", "apply", fields)])
    }
    let header: UInt64 = 1 << 32 | 1
    var words = [UInt32(1), 32, 0, 0, 0, 0, 0, UInt32.max].map(\.littleEndian)
    let decoded = try words.withUnsafeBytes { try schema(6).decode(header: header, memory: $0) }
    words[7] = 0
    #expect(decoded[0]["f5"] == .int(-1))
    #expect(decoded[0]["f0"] == nil)
    #expect(decoded[0]["f6"] == nil)
    #expect(throws: Schema.DecodeError.invalidInterface) {
        try words.withUnsafeBytes { try schema(7).decode(header: header, memory: $0) }
    }
}

@Test func modifierRefusesIsolation() throws {
    let plain = chain("item.metallic()")
    _ = try surface.compile(plain)
    let isolated = SourceFile(name: plain.name, source: plain.source.split(separator: "\n").dropLast().joined(separator: "\n")
        + "\n@MainActor func finish(_ item: Model) -> Model { item.metallic() }")
    #expect(throws: CompilerDiagnostic.self) { try surface.compile(isolated) }
}
