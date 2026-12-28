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
