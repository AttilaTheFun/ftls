#if !os(WASI)
@testable import FTLS
import FTLSCore
import Foundation
import Testing

private typealias Owned = SDKProfileIndex.Owned
private let start = 65536
private let sample = """
    import Paint
    public func swatch() -> Ink { Ink.blue }
    """
private let blue = Owned.Property(module: "Paint", name: "blue", id: "paint.blue", accessor: "address", storage: "stored")
private let red = Owned.Property(module: "Extra", name: "red", id: "extra.red", accessor: nil, storage: nil)

private func staticBase() -> [UInt8] {
    var image = WasmBuffer(), exports = WasmBuffer()
    image.bytes = [0,97,115,109,1,0,0,0,
                   1,30,5, 0x60,2,127,127,1,127, 0x60,2,127,127,0, 0x60,1,127,0,
                   0x60,5,127,127,125,127,127,0,
                   0x60,3,127,127,127,0,
                   3,9,8,0,1,1,2,3,1,2,4, 4,4,1,0x70,0,1, 5,4,1,1,1,3,
                   6,16,3, 127,0,0x41,16,11, 127,0,0x41,32,11, 127,0,0x41,48,11]
    exports.byte(13)
    for (name, kind, slot) in [("mem",2,0), ("table",1,0), ("metadata",3,0), ("descriptor",3,1), ("stored",3,2),
                               ("address",0,0), ("copy",0,1), ("take",0,2), ("drop",0,3), ("blend",0,4),
                               ("leaf",0,5), ("release",0,6), ("invoke",0,7)] {
        exports.unsigned(name.utf8.count)
        exports.bytes += name.utf8
        exports.unsigned(kind)
        exports.unsigned(slot)
    }
    image.section(7, exports)
    image.bytes += [10,27,8, 4,0,0x41,0,11, 2,0,11, 2,0,11, 2,0,11, 2,0,11,
                    2,0,11, 2,0,11, 2,0,11]
    return image.bytes
}

private func profile(size: Int = 20, stride: Int = 32, bytes: Int = 64, metadata: String = "metadata",
                     copy: String = "copy", take: String = "take", drop: String = "drop",
                     convention: String = "static-let-borrowed-address-typed-owned-copy",
                     properties: [Owned.Property] = [blue, red], method: Owned.Method? = nil,
                     callbacks: SDKProfileIndex.Callbacks? = nil) throws -> SDKProfile {
    let base = staticBase(), baseKey = String(repeating: "a", count: 64)
    let indexKey = String(repeating: "b", count: 64)
    let abi = method == nil ? "swift-wasm-static-v1" : "swift-wasm-owned-v2"
    let pin = SDKProfile.Pin(target: "wasm32-unknown-wasip1", language: "6",
                             abi: callbacks == nil ? abi : "swift-wasm-callback-v1",
                             baseSHA256: baseKey, indexSHA256: indexKey)
    let recipe = Owned(type: "Ink", id: "paint.ink", metadata: metadata, descriptor: "descriptor",
                       size: size, stride: stride, alignment: 16, copy: copy, take: take, destroy: drop,
                       convention: convention, properties: properties, method: method)
    let index = SDKProfileIndex(target: pin.target, language: pin.language, abi: pin.abi, module: "Paint",
        baseSHA256: baseKey, memory: "mem", table: "table", pages: 1, maximumPages: 3,
        tableStart: 1, dataStart: start, dataBytes: bytes, layouts: [], declarations: [], families: [],
        owned: recipe, callbacks: callbacks)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try SDKProfile(pin: pin, base: base, index: Array(encoder.encode(index)),
        sha256: { $0 == base ? baseKey : indexKey },
        decode: { try JSONDecoder().decode(SDKProfileIndex.self, from: Data($0)) },
        encode: { Array(try encoder.encode($0)) }, validateBase: { _ in })
}

@Test func sdkStaticOwnsOnlyItsCopy() throws {
    let p = try profile()
    let candidate = try p.compile(SourceFile(name: "Ink.swift", source: sample))
    let client = candidate.client
    #expect(client.data == start..<(start + 64))
    #expect(client.functions.map(\.symbol) == ["address", "copy", "take", "drop"])
    #expect(client.functions[0].signature.results == [0x7f])
    let explicit = try p.compile(SourceFile(name: "Ink.swift", source: sample.replacing("Ink.blue", with: "return Ink.blue")))
    #expect(explicit.client == client)
    try candidate.validate(client, reserved: client.data, tableStart: 1)
    var forged = client
    forged.functions.swapAt(1, 2)
    #expect(throws: SDKProfile.Failure.self) {
        try candidate.validate(forged, reserved: client.data, tableStart: 1)
    }
}

@Test func sdkStaticRefusesInvalidOwnership() {
    #expect(throws: SDKProfile.Failure.self) { try profile(size: Int.max) }
    #expect(throws: SDKProfile.Failure.self) { try profile(stride: 16) }
    #expect(throws: SDKProfile.Failure.self) { try profile(bytes: 63) }
    #expect(throws: SDKProfile.Failure.self) { try profile(metadata: "descriptor") }
    #expect(throws: SDKProfile.Failure.self) { try profile(metadata: "copy") }
    #expect(throws: SDKProfile.Failure.self) { try profile(copy: "unknown") }
    #expect(throws: SDKProfile.Failure.self) { try profile(take: "copy") }
    #expect(throws: SDKProfile.Failure.self) { try profile(drop: "address") }
    #expect(throws: SDKProfile.Failure.self) { try profile(convention: "mutable") }
    #expect(throws: SDKProfile.Failure.self) { try profile(properties: [blue, blue]) }
    for (module, accessor) in [("Paint", nil), ("Extra", "address"), ("Paint", "metadata"), ("Paint", "take")] {
        let item = Owned.Property(module: module, name: "value", id: "test", accessor: accessor, storage: "stored")
        #expect(throws: SDKProfile.Failure.self) { try profile(properties: [item]) }
    }
}

@Test func sdkStaticChecksUseSiteAndImport() throws {
    let p = try profile()
    for text in ["Ink.green", "Ink.blue()", "Other.blue", "try Ink.blue", "Ink.blue.more", "Ink.blue; Ink.blue"] {
        let input = SourceFile(name: "Ink.swift", source: sample.replacing("Ink.blue", with: text))
        #expect(throws: CompilerDiagnostic.self) { try p.compile(input) }
    }
    do {
        _ = try p.compile(SourceFile(name: "Ink.swift", source: sample.replacing("blue", with: "red")))
        Issue.record("accepted an unimported static")
    } catch let diagnostic as CompilerDiagnostic {
        #expect(diagnostic.message.contains("import Extra"))
        #expect(diagnostic.line == 2)
    }
}

private func blend(_ symbol: String = "blend", caseID: String = "tone.warm",
                   convention: String = "indirect-owned-tag-f32-guaranteed-self-error") -> Owned.Method {
    Owned.Method(id: "ink.blend", name: "blended", symbol: symbol, convention: convention,
                 enumName: "Tone", enumID: "ink.tone", caseName: "warm", caseID: caseID, tag: 2, label: "amount")
}

private let mixed = """
    import Paint
    public func swatch(_ ink: Ink, _ x: Float) -> Ink { ink.blended(.warm, amount: x) }
    """

@Test func sdkStaticMethodStorage() throws {
    let p = try profile(bytes: 128, method: blend())
    let candidate = try p.compile(SourceFile(name: "Mix.swift", source: mixed))
    let c = candidate.client
    #expect(c.functions.map(\.symbol) == ["copy", "take", "drop", "blend"])
    #expect(c.data == start..<(start + 128))
    #expect(c.borrowedInput == start + 96)
    try candidate.validate(c, reserved: c.data, tableStart: 1)
    var forged = c
    forged.borrowedInput = start + 64
    #expect(throws: SDKProfile.Failure.self) {
        try candidate.validate(forged, reserved: c.data, tableStart: 1)
    }
    let literal = sample.replacing("Ink.blue", with: "Ink.blue.blended(.warm, amount: 0.53)")
    let first = try p.compile(SourceFile(name: "Mix.swift", source: literal)).client
    #expect(first.borrowedInput == nil)
    #expect(first.functions.map(\.symbol) == ["address", "copy", "take", "drop", "blend"])
    #expect(first.data == start..<(start + 96))
    let midpoint = literal.replacing("0.53", with: "1.0000000596046448")
    let exact = literal.replacing("0.53", with: "1.0")
    #expect(try p.compile(SourceFile(name: "Mix.swift", source: midpoint)).client ==
        p.compile(SourceFile(name: "Mix.swift", source: exact)).client)
    let edit = literal.replacing("0.53", with: "0.81")
    let second = try p.compile(SourceFile(name: "Mix.swift", source: edit)).client
    #expect(first.bytes != second.bytes)
    let narrow = try profile(bytes: 127, method: blend())
    #expect(throws: CompilerDiagnostic.self) { try narrow.compile(SourceFile(name: "Mix.swift", source: mixed)) }
}

@Test func sdkStaticRejectsUnprovenMethod() throws {
    #expect(throws: SDKProfile.Failure.self) { try profile(method: blend("address")) }
    #expect(throws: SDKProfile.Failure.self) { try profile(method: blend("copy")) }
    #expect(throws: SDKProfile.Failure.self) { try profile(method: blend(caseID: "paint.ink")) }
    #expect(throws: SDKProfile.Failure.self) { try profile(method: blend(convention: "consuming")) }
    let legacy = try profile(bytes: 128)
    #expect(throws: CompilerDiagnostic.self) { try legacy.compile(SourceFile(name: "Mix.swift", source: mixed)) }
    let p = try profile(bytes: 128, method: blend())
    for (text, replacement) in [
        (".warm", ".cold"), (".warm", ".warm()"), (".warm", "Other.warm"),
        ("blended", "mutate"), ("amount:", "value:"), ("amount:", ""), ("amount: x", "amount: y"),
        ("_ ink", "color ink"), ("_ ink", "ink"), ("ink: Ink", "ink: inout Ink"),
        ("ink: Ink", "ink: consuming Ink"), ("ink: Ink", "ink: borrowing Ink"),
        ("_ x: Float", "_ x: Double"), ("_ x: Float", "_ x: Float = 0.1"),
        ("ink.blended", "try ink.blended"), ("ink.blended", "ink?.blended"),
        ("ink.blended", "other.blended"), ("ink.blended", "ink.blended(.warm, amount: x).blended")
    ] {
        let input = SourceFile(name: "Mix.swift", source: mixed.replacing(text, with: replacement))
        #expect(throws: CompilerDiagnostic.self, "unexpectedly accepted \(input.source)") { try p.compile(input) }
    }
    let shadow = "import Paint\npublic func swatch(_ Ink: Float) -> Ink { Ink.blue.blended(.warm, amount: Ink) }"
    #expect(throws: CompilerDiagnostic.self) { try p.compile(SourceFile(name: "Mix.swift", source: shadow)) }
}

private func callbacks(_ signature: String = "() -> [Node]", adapter: String? = "invoke", effect: String? = nil)
    -> SDKProfileIndex.Callbacks {
    .init(module: "Probe", calls: [
        .init(name: "visit", id: "probe.visit", declaration: "func visit(_ body: \(signature)) -> [Node]",
              adapter: adapter, effect: effect)
    ], leaf: "leaf", drop: "release", resultStride: 4)
}

@Test func sdkCallbackDeclarationControlsEligibility() throws {
    for (effect, signature) in [
        ("@escaping", "@escaping () -> [Node]"), ("@autoclosure", "@autoclosure () -> [Node]"),
        ("@Sendable", "@Sendable () -> [Node]"), ("async", "() async -> [Node]"),
        ("throws", "() throws -> [Node]"), ("closure type", "(Int) -> [Node]")
    ] {
        #expect(throws: SDKProfile.Failure.self) {
            try profile(bytes: 512, method: blend(), callbacks: callbacks(signature))
        }
        let denied = callbacks(signature, adapter: nil, effect: effect == "closure type" ? nil : effect)
        let p = try profile(bytes: 512, method: blend(), callbacks: denied)
        #expect(throws: SDKProfile.Failure.invalid("visit: \(effect)")) { try p.scopedCalls(["visit"]) }
    }
    #expect(throws: SDKProfile.Failure.self) {
        try profile(bytes: 512, method: blend(), callbacks: callbacks(adapter: "blend"))
    }
}

@Test func sdkCallbackPlanBoundsAndIdentity() throws {
    let p = try profile(bytes: 432, method: blend(), callbacks: callbacks())
    let plan = try p.scopedCalls(Array(repeating: "visit", count: 8))
    let c = plan.client
    #expect(c.table == 1..<9)
    #expect(c.data == start..<(start + 432))
    #expect(c.borrowedInput == start)
    #expect(c.functions.map(\.symbol) == ["copy", "drop", "leaf", "release", "invoke"])
    try plan.validate(c, reserved: c.data, tableStart: 1)
    var forged = c
    forged.table = 0..<8
    #expect(throws: SDKProfile.Failure.self) { try plan.validate(forged, reserved: c.data, tableStart: 1) }
    #expect(throws: SDKProfile.Failure.self) { try plan.validate(c, reserved: c.data, tableStart: 0) }
    #expect(throws: SDKProfile.Failure.range("callback depth")) { try p.scopedCalls([]) }
    #expect(throws: SDKProfile.Failure.range("callback depth")) {
        try p.scopedCalls(Array(repeating: "visit", count: 9))
    }
    let small = try profile(bytes: 431, method: blend(), callbacks: callbacks())
    let large = try profile(size: 256, stride: 256, bytes: 4096, method: blend(), callbacks: callbacks())
    for value in [small, large] {
        #expect(throws: SDKProfile.Failure.range("callback frame")) { try value.scopedCalls(["visit"]) }
    }
}

@Test func sdkRefusalReasonsUseDeclarationFragments() {
    typealias SDK = SDKProfileFamilies
    for name in ["asyncLoad", "escaping", "rethrowsError", "async", "throws"] {
        #expect(SDK.modifier(kind: "identifier", spelling: name) == nil)
        #expect(SDK.modifier(kind: "text", spelling: name) == nil)
    }
    #expect(SDK.modifier(kind: "keyword", spelling: "async") == "async")
    #expect(SDK.modifier(kind: "attribute", spelling: "@escaping ") == "@escaping")
    #expect(SDK.modifier(kind: "attribute", spelling: "@Sendable") == "@Sendable")
    let permitted = SDKProfileIndex.Callbacks.Call(
        name: "asyncLoad", id: "test", declaration: "func asyncLoad(_ body: () -> [Node]) -> [Node]",
        adapter: "invoke")
    #expect(permitted.refusal == nil)
    let refused = SDKProfileIndex.Callbacks.Call(
        name: "asyncLoad", id: "test", declaration: "func asyncLoad(_ body: (Int) -> [Node]) -> [Node]",
        adapter: nil)
    #expect(refused.refusal == "closure type")
}
#endif
