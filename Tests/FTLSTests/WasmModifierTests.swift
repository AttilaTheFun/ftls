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
