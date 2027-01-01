#if !os(WASI)
@testable import FTLS
@_spi(SDKClients) import FTLSCore
import Foundation
import Testing

private typealias Profile = SDKProfile
private typealias Index = SDKProfileIndex
private let baseKey = String(repeating: "b", count: 64)
private let indexKey = String(repeating: "e", count: 64)
private let target = "wasm32-unknown-wasip1"
private let abi = "swift-wasm-f32-v1"
private let pin = Profile.Pin(target: target, language: "6", abi: abi, baseSHA256: baseKey, indexSHA256: indexKey)
private let start = 2 * 65536
private let reserved = start..<(start + 64)
private let source = """
    import Sample
    public func apply(_ a: Pair, _ s: Float, _ b: Pair) -> Pair {
        Rotor(axis: a, factor: s).move(b)
    }
    """

private func file(_ text: String = source) -> SourceFile { SourceFile(name: "Use.swift", source: text) }

// Two ordinary functions, a bounded memory and a table. Neither SDK name
// nor any address or type in this synthetic base comes from the production SDK.
private func module() -> [UInt8] {
    var wasm = WasmBuffer()
    wasm.bytes = [0, 97, 115, 109, 1, 0, 0, 0]
    var types = WasmBuffer(), functions = WasmBuffer(), exports = WasmBuffer(), code = WasmBuffer()
    types.byte(2)
    functions.bytes = [2, 0, 1]
    code.byte(2)
    for count in [3, 4] {
        types.bytes += [0x60, UInt8(count + 3), 0x7f]
        types.bytes += repeatElement(0x7d, count: count)
        types.bytes += [0x7f, 0x7f, 0]
        code.bytes += [2, 0, 0x0b]
    }
    wasm.section(1, types)
    wasm.section(3, functions)
    wasm.bytes += [4, 4, 1, 0x70, 0, 7, 5, 4, 1, 1, 2, 4]
    exports.byte(4)
    for (name, kind, index) in [("create",0,0), ("rotate",0,1), ("storage",2,0), ("callbacks",1,0)] {
        exports.unsigned(name.utf8.count)
        exports.bytes += name.utf8
        exports.unsigned(kind)
        exports.unsigned(index)
    }
    wasm.section(7, exports)
    wasm.section(10, code)
    return wasm.bytes
}

private func fixture(convention: String = "indirect-f32-unused-context-error",
                     symbol: String = "rotate", offset: Int = 4, bytes: Int = 64,
                     table: Int = 7, data: Int = start, duplicate: Bool = false,
                     methods: [Index.Overload] = [.init(id: "move", labels: ["_"])],
                     methodCount: Int = 1) -> Index {
    let pair = Index.Layout(name: "Pair", size: 8, stride: 8, alignment: 4, offsets: [0, offset])
    let rotor = Index.Layout(name: "Rotor", size: 8, stride: 8, alignment: 4, offsets: [0, 4])
    return Index(target: target, language: "6", abi: abi, module: "Sample", baseSHA256: baseKey,
        memory: "storage", table: "callbacks", pages: 2, maximumPages: 4, tableStart: table,
        dataStart: data, dataBytes: bytes, layouts: duplicate ? [pair, rotor, rotor] : [pair, rotor], declarations: [
            .init(name: "Rotor", symbol: "create", convention: convention, id: "init", receiver: nil,
                  parameters: [.init(label: "axis", type: "Pair"), .init(label: "factor", type: "Float")],
                  result: "Rotor"),
            .init(name: "move", symbol: symbol, convention: convention, id: "move", receiver: "Rotor",
                  parameters: [.init(label: "_", type: "Pair")], result: "Pair"),
        ], families: [
            .init(name: "Rotor", receiver: nil, count: 2, members: [
                .init(id: "init", labels: ["axis", "factor"]), .init(id: "other", labels: ["from"])]),
            .init(name: "move", receiver: "Rotor", count: methodCount, members: methods),
        ])
}

private func profile(_ index: Index = fixture(), release: Profile.Pin = pin) throws -> Profile {
    let base = module()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = Array(try encoder.encode(index))
    // Fixed test tokens. The separate SDK control hashes real files.
    return try Profile(pin: release, base: base, index: bytes,
        sha256: { $0 == base ? baseKey : indexKey },
        decode: { try JSONDecoder().decode(Index.self, from: Data($0)) },
        encode: { Array(try encoder.encode($0)) }, validateBase: { _ in })
}

private func syntheticBuilder(_ body: String, ambiguous: Bool = false) throws -> SceneProgram {
    typealias Families = SDKProfileFamilies
    typealias Parameter = Families.Parameter
    func entry(_ owner: String, _ name: String, _ types: [String], _ result: String) -> Families.Entry {
        .init(module: "Shapes", owner: owner, id: owner + name, name: name,
              kind: name == "init" ? "swift.init" : "swift.type.method", receiver: nil,
              parameters: types.map { Parameter(label: "_", type: $0, hasDefault: false) },
              result: result, symbol: owner + name)
    }
    let shape = entry("Shape", "init", ["Vector3"], "Shape")
    var entries = [
        entry("Scene", "init", ["String", "() -> [Node]"], "Scene"), shape,
        entry("SceneBuilder", "buildExpression", ["Shape"], "[Node]"),
        entry("SceneBuilder", "buildBlock", ["[Node]"], "[Node]")
    ]
    if ambiguous { entries.append(shape) }
    let input = file("import Shapes\nfunc demo() -> Scene { return Scene(\"🌙\") { \(body) } }")
    let t = try NativeParser(builderClosures: true).parse(input)
    let fn = try #require(t.functions.first)
    return try SceneProgram(tree: t, function: fn, index: .init(graph: "", values: [], entries: entries))
}

@Test func sdkSceneResolvesImplicitBuilderCalls() throws {
    let program = try syntheticBuilder("Shape([-1.25, -0, 1.0000000596046448])")
    #expect(program.name == "demo")
    guard case .call(let outer, let args) = program.block,
          case .call(let inner, let inputs)? = args.first ?? nil,
          case .call(let shape, let values)? = inputs.first ?? nil,
          case .lanes(_, let lanes)? = values.first ?? nil else {
        Issue.record("missing typed builder expressions")
        return
    }
    #expect(outer.name == "buildBlock")
    #expect(inner.name == "buildExpression")
    #expect(shape.owner == "Shape")
    #expect(lanes.map(\.bitPattern) == [0xbfa0_0000, 0, 0x3f80_0000, 0])
}

@Test func sdkSceneRefusesUnresolvedExpressions() {
    let valid = "Shape([1, 2, 3])"
    #expect(throws: CompilerDiagnostic.self) { try syntheticBuilder(valid, ambiguous: true) }
    for body in [
        "Shape([0, 1])", "Shape(eye: [1, 2, 3])", "Shape([0, x, 1])", "Shape([1, 2, 3]) {}",
        "Shape()", "return \(valid)", "if true { \(valid) }", "\(valid).unknown()",
        Array(repeating: valid, count: 9).joined(separator: "\n")
    ] {
        #expect(throws: CompilerDiagnostic.self) { try syntheticBuilder(body) }
    }
}

@Test func sdkProfileReadsRealSignaturesAndRanges() throws {
    let p = try profile()
    let checked = try p.compile(file())
    let a = checked.client
    #expect(a.functions.map(\.symbol) == ["create", "rotate"])
    #expect(a.functions.map(\.signature.parameters.count) == [6, 7])
    #expect(a.data == start..<(start + 16))
    #expect(a.table == 7..<7)
    try checked.validate(a, reserved: reserved, tableStart: 7)
    let edited = try p.compile(file(source.replacing("factor: s", with: "factor: -s")))
    #expect(edited.client.bytes != a.bytes)
    #expect(try p.compile(file()).client == a)
}

@Test func sdkProfileReleaseIdentity() throws {
    for (field, error) in ["base SHA-256", "index SHA-256", "target", "language mode", "ABI version"].enumerated() {
        let wrong = Profile.Pin(target: field == 2 ? "other" : target, language: field == 3 ? "5" : "6",
            abi: field == 4 ? "other" : abi, baseSHA256: field == 0 ? indexKey : baseKey,
            indexSHA256: field == 1 ? baseKey : indexKey)
        #expect(throws: Profile.Failure.mismatch(error)) { try profile(release: wrong) }
    }
}

@Test func sdkProfileChecksMemoryAndTable() throws {
    for address in [0, start - 16, start + 1, Int.max, 4 * 65536] {
        #expect(throws: Profile.Failure.range("data")) { try profile(fixture(data: address)) }
    }
    #expect(throws: Profile.Failure.mismatch("table")) { try profile(fixture(table: 8)) }
    let checked = try profile().compile(file())
    #expect(throws: Profile.Failure.range("table")) {
        try checked.validate(checked.client, reserved: reserved, tableStart: 8)
    }
    #expect(throws: Profile.Failure.range("data")) {
        try checked.validate(checked.client, reserved: start..<(start + 4), tableStart: 7)
    }
}

@Test func sdkProfileRejectsModifiedBindingsAndCode() throws {
    let checked = try profile().compile(file())
    func rejects(_ change: (inout Profile.Client) -> Void) {
        var copy = checked.client
        change(&copy)
        #expect(throws: Profile.Failure.self) { try checked.validate(copy, reserved: reserved, tableStart: 7) }
    }
    rejects { $0.functions[0].symbol = "other" }
    rejects { $0.functions[0].signature = .init(parameters: [], results: []) }
    rejects { $0.profile = "other" }
    rejects { $0.memory = "other" }
    rejects { $0.data = (start - 8)..<(start + 8) }
    rejects { $0.table = 6..<7 }
    rejects { $0.entry = "other" }
    rejects { $0.bytes += [8, 1, 0] } // Start
    rejects { $0.bytes += [7, 5, 1, 1, 120, 0, 0] } // Extra export
    rejects { $0.bytes += [11, 7, 1, 0, 0x41, 0, 11, 1, 42] } // Write into base memory
    rejects { $0.bytes += [0, 3, 2, 77, 110] } // Undeclared custom section
}

@Test func sdkProfileReportsTheFirstUnsupportedUse() throws {
    for (index, input, name) in [
        (fixture(offset: 8), source, "Pair"),
        (fixture(symbol: "missing"), source, "move"),
        (fixture(convention: "unknown"), source, "Rotor"),
        (fixture(bytes: 8), source, "move"),
        (fixture(), source.replacing(".move", with: ".unknown"), "unknown"),
        (fixture(), source.replacing("axis:", with: "wrong:"), "Rotor"),
    ] {
        do {
            _ = try profile(index).compile(file(input))
            Issue.record("accepted unsupported \(name)")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == "Use.swift")
            #expect(error.line >= 2 && error.column > 0)
            #expect(error.message.contains(name))
        }
    }
}

@Test func sdkProfileRejectsDuplicateOwnersAndWrongProviderTypes() throws {
    #expect(throws: Profile.Failure.duplicate("Rotor")) { try profile(fixture(duplicate: true)) }
    #expect(throws: Profile.Failure.duplicate("create")) { try profile(fixture(symbol: "create")) }
    var bytes = module()
    // The first declaration really takes f32. Replace one parameter with i32.
    let slot = try #require(bytes.firstIndex(of: 0x7d))
    bytes[slot] = 0x7f
    let index = fixture()
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    let value = try Profile(pin: pin, base: bytes, index: Array(e.encode(index)),
        sha256: { $0 == bytes ? baseKey : indexKey }, decode: { _ in index },
        encode: { Array(try e.encode($0)) }, validateBase: { _ in })
    do {
        _ = try value.compile(file())
        Issue.record("accepted an incorrect Wasm signature")
    } catch let error as CompilerDiagnostic {
        #expect(error.message.contains("Rotor"))
        #expect(error.line == 3)
    }
}

@Test func sdkProfileMalformedBase() throws {
    var bytes = module()
    bytes += [8, 1, 0]
    #expect(throws: SDKBaseExports.Problem.start) { try SDKBaseExports(bytes) }
    #expect(throws: SDKBaseExports.Problem.imports) { try SDKBaseExports(Array(bytes.prefix(8)) + [2, 1, 1]) }
    #expect(throws: SDKBaseExports.Problem.malformed) {
        try SDKBaseExports(Array(bytes.prefix(8)) + [1, 255, 255, 255, 255, 127])
    }
}

@Test func sdkProfileRejectsUnsupportedFunctionFormsAtSource() throws {
    let p = try profile()
    let cases: [(String, String, Int)] = [
        ("a: Pair", "a: inout Pair", 2),
        ("a: Pair", "a: consuming Pair", 2),
        ("a: Pair", "a: borrowing Pair", 2),
        ("b: Pair", "b: Pair...", 2),
        ("s: Float", "s: Float = 1", 2),
        ("_ a:", "axis a:", 2),
        ("apply(", "apply<T>(", 2),
        (") -> Pair", ") rethrows -> Pair", 2),
        ("public func", "@inlinable public func", 2),
        ("public func", "@_cdecl(\"apply\") public func", 2),
        ("Rotor(", "let unused = b\n    Rotor(", 3),
        ("Rotor(", "try Rotor(", 3),
        ("Rotor(", "await Rotor(", 3),
        (".move", "?.move", 3),
    ]
    for (from, to, line) in cases {
        do {
            _ = try p.compile(file(source.replacing(from, with: to)))
            Issue.record("accepted \(to)")
        } catch let error as CompilerDiagnostic {
            #expect(error.file == "Use.swift")
            #expect(error.line == line, "\(to)")
            #expect(error.column > 0)
        }
    }
}

@Test func sdkProfileShadowsSDKNames() throws {
    let p = try profile()
    let shadow = source.replacing("_ b:", with: "_ Rotor:").replacing(".move(b)", with: ".move(Rotor)")
    do {
        _ = try p.compile(file(shadow))
        Issue.record("parameter was resolved as a constructor")
    } catch let error as CompilerDiagnostic {
        #expect(error.line == 3)
        #expect(error.message.contains("Rotor"))
    }
    let same = source.replacing("_ b:", with: "_ apply:").replacing(".move(b)", with: ".move(apply)")
    #expect(try p.compile(file(same)).client == p.compile(file()).client)
}

@Test func sdkProfileRequiresCompleteUnambiguousOverloads() throws {
    let listed = Index.Overload(id: "move", labels: ["_"])
    let other = Index.Overload(id: "other", labels: ["_"])
    let optional = Index.Overload(id: "defaults", labels: nil)
    for index in [
        fixture(methodCount: 2), // producer saw a second overload but omitted it
        fixture(methods: [other]), // the lowerable declaration isn't in the graph
        fixture(methods: [listed, other], methodCount: 2),
        fixture(methods: [listed, optional], methodCount: 2),
        fixture(methods: [listed, listed], methodCount: 2),
    ] {
        do {
            _ = try profile(index).compile(file())
            Issue.record("accepted an unproven overload")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains("overload set for 'move'"))
            #expect(error.line == 3)
        }
    }
}
#endif
