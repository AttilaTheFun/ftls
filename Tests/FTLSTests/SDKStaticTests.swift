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
                   1,16,3, 0x60,2,127,127,1,127, 0x60,2,127,127,0, 0x60,1,127,0,
                   3,5,4,0,1,1,2, 4,4,1,0x70,0,1, 5,4,1,1,1,3,
                   6,16,3, 127,0,0x41,16,11, 127,0,0x41,32,11, 127,0,0x41,48,11]
    exports.byte(9)
    for (name, kind, slot) in [("mem",2,0), ("table",1,0), ("metadata",3,0), ("descriptor",3,1), ("stored",3,2),
                               ("address",0,0), ("copy",0,1), ("take",0,2), ("drop",0,3)] {
        exports.unsigned(name.utf8.count)
        exports.bytes += name.utf8
        exports.unsigned(kind)
        exports.unsigned(slot)
    }
    image.section(7, exports)
    image.bytes += [10,15,4, 4,0,0x41,0,11, 2,0,11, 2,0,11, 2,0,11]
    return image.bytes
}

private func profile(size: Int = 20, stride: Int = 32, bytes: Int = 64, metadata: String = "metadata",
                     copy: String = "copy", take: String = "take", drop: String = "drop",
                     convention: String = "static-let-borrowed-address-typed-owned-copy",
                     properties: [Owned.Property] = [blue, red]) throws -> SDKProfile {
    let base = staticBase(), baseKey = String(repeating: "a", count: 64)
    let indexKey = String(repeating: "b", count: 64)
    let pin = SDKProfile.Pin(target: "wasm32-unknown-wasip1", language: "6", abi: "swift-wasm-static-v1",
                             baseSHA256: baseKey, indexSHA256: indexKey)
    let recipe = Owned(type: "Ink", id: "paint.ink", metadata: metadata, descriptor: "descriptor",
                       size: size, stride: stride, alignment: 16, copy: copy, take: take, destroy: drop,
                       convention: convention, properties: properties)
    let index = SDKProfileIndex(target: pin.target, language: pin.language, abi: pin.abi, module: "Paint",
        baseSHA256: baseKey, memory: "mem", table: "table", pages: 1, maximumPages: 3,
        tableStart: 1, dataStart: start, dataBytes: bytes, layouts: [], declarations: [], families: [], owned: recipe)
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
#endif
