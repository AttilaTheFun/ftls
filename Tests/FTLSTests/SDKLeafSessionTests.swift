#if !os(WASI)
@testable import FTLS
import Testing
import Foundation

// Test the host boundary with a tiny independent SDK fixture. These tokens
// identify test inputs only. The offline trial uses actual SHA-256 digests.
private typealias Index = SDKLeafIndex
private typealias Session = SDKLeafSession
private let key = String(repeating: "a", count: 64)
private let token = String(repeating: "b", count: 64)
private let code: [UInt8] = [0, 0x20, 0, 0x20, 1, 0x61, 0x0b]
private let target = Index.Identity(
    target: "wasm32-unknown-wasip1", swiftRelease: "test", ownerRelease: "first", ownerRevision: "abc",
    moduleSHA256: token, archiveSHA256: key, features: ["+multivalue"])
private let release = Session.Release(identity: target, module: "Sample", indexSHA256: token, features: target.features)
private let valid = "import Sample\npublic func check(_ a: Axis, _ b: Axis) -> Bool { matches(a, b) }"

private func fixture() -> Index {
    let record = Index.Record(name: "Sample.Axis", size: 8, stride: 8, alignment: 8,
                              fields: [.init(name: "value", type: "Swift.Double", offset: 0)])
    let parameter = Index.Parameter(label: "_", type: record.name)
    let function = Index.Function(id: "s:fixture", name: "matches", receiver: nil,
        parameters: [parameter, parameter], symbol: "$sfixture", member: "Sample.o", bodySHA256: key,
        arguments: [.init(role: .argument, argument: 0, path: ["value"]),
                    .init(role: .argument, argument: 1, path: ["value"]),
                    .init(role: .context, used: false), .init(role: .error, used: false)],
        result: .init(kind: .direct, type: "Swift.Bool", offsets: []))
    return Index(format: 1, module: "Sample", identity: target, records: [record], functions: [function])
}

private func encode(_ index: Index) throws -> [UInt8] {
    let json = JSONEncoder()
    json.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return Array(try json.encode(index))
}

private struct Host {
    var session = Session()
    var reads = 0
    var published = 0

    mutating func edit(_ source: String = valid, document: [UInt8]? = nil,
                       body: [UInt8] = code, accept: Bool = true, authenticate: Bool = true) throws {
        let bytes = try document ?? encode(fixture())
        try session.activate(.init(name: "Input.swift", source: source), release: release, bytes: bytes,
            digest: { $0 == bytes && authenticate ? token : ($0 == code ? key : "") },
            decode: { try JSONDecoder().decode(Index.self, from: Data($0)) }, encode: encode,
            load: { _ in reads += 1; return body },
            validateGuest: { image in
                guard accept, image.starts(with: [0, 97, 115, 109]) else { throw Index.Failure.body }
            })
        published += 1
    }
}

@Test func sdkLeafReusesCheckedCodeAfterEdit() throws {
    var host = Host()
    try host.edit()
    let first = try #require(host.session.active)
    #expect(host.reads == 1)
    let edit = valid.replacingOccurrences(of: "matches(a, b)", with: "matches(b, a)")
    try host.edit(edit)
    var fresh = Host()
    try fresh.edit(edit)
    #expect(host.session.active != first)
    #expect(host.session.active == fresh.session.active)
    try host.edit()
    #expect(host.session.active == first)
    #expect(host.reads == 1)
    #expect(host.published == 3)
}

@Test func sdkLeafFailedSelectionPreservesGuest() throws {
    var host = Host()
    try host.edit()
    let original = try #require(host.session.active)
    for source in [
        valid + " trailing", valid + "\nstruct Other { let x: Int }",
        valid + "\nimport Elsewhere", valid + "\n" + valid,
        valid.replacingOccurrences(of: "a: Axis", with: "a: Int"),
        valid.replacingOccurrences(of: "Bool", with: "Axis"),
        valid.replacingOccurrences(of: "matches(a, b)", with: "matches(first: a, b)"),
        valid.replacingOccurrences(of: "matches(a, b)", with: "matches(a, 1)"),
        valid.replacingOccurrences(of: "matches(a, b)", with: "a.matches(b)"),
        valid.replacingOccurrences(of: "->", with: "async ->"),
        valid.replacingOccurrences(of: "->", with: "throws ->"),
        valid.replacingOccurrences(of: "check", with: "matches"),
    ] {
        #expect(throws: (any Error).self) { try host.edit(source) }
        #expect(host.session.active == original)
    }
    #expect(throws: Index.Failure.self) { try host.edit(accept: false) }
    #expect(throws: Index.Failure.self) { try host.edit(authenticate: false) }
    #expect(host.session.active == original)
    #expect(host.published == 1)
    try host.edit()
    #expect(host.reads == 1)
}

private func refuse(_ original: String, _ replacement: String, body: [UInt8] = code) throws {
    var host = Host()
    try host.edit()
    let prior = try #require(host.session.active)
    let text = try String(decoding: encode(fixture()), as: UTF8.self)
    let changed = text.replacingOccurrences(of: original, with: replacement)
    try #require(text != changed)
    #expect(throws: (any Error).self) { try host.edit(document: Array(changed.utf8), body: body) }
    #expect(host.session.active == prior)
    #expect(host.published == 1)
    try host.edit()
    #expect(host.session.active == prior)
    #expect(host.reads == (body == code ? 1 : 2))
}

@Test func sdkLeafWrongPin() throws { try refuse("first", "second") }
@Test func sdkLeafWrongArtifact() throws { try refuse(token, String(repeating: "0", count: 64)) }
@Test func sdkLeafWrongSignature() throws { try refuse("\"f64\"", "\"f32\"") }
@Test func sdkLeafUsedContextOrError() throws { try refuse("\"used\":false", "\"used\":true") }
@Test func sdkLeafUnknownDependency() throws { try refuse("\"format\":1", "\"dependency\":\"X\",\"format\":1") }
@Test func sdkLeafUnresolvedRelocation() throws { try refuse("\"format\":1", "\"format\":1,\"relocations\":[0]") }
@Test func sdkLeafRepeatedOwner() throws { try refuse("\"module\":\"Sample\"", "\"module\":\"Sample\",\"module\":\"Sample\"") }
@Test func sdkLeafUnexpectedSret() throws { try refuse("\"direct\"", "\"sret\"") }
@Test func sdkLeafWrongLayout() throws { try refuse("\"offset\":0", "\"offset\":4") }
@Test func sdkLeafDamagedBody() throws {
    try refuse("\"bodySHA256\":\"\(key)\"", "\"bodySHA256\":\"\(String(repeating: "c", count: 64))\"", body: [0, 0x0b])
}
#endif
