// Private offline oracle. Build against FTLS with testing enabled.
// The host authenticates release bytes independently of the client's source.
import Foundation
import FTLSCore
@testable import FTLS

private struct Refusal: Error { let message: String }

private func sha256(_ data: Data) throws -> String {
    let task = Process(), pipe = Pipe(), output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["shasum", "-a", "256"]
    task.standardOutput = output
    task.standardInput = pipe
    try task.run()
    try pipe.fileHandleForWriting.write(contentsOf: data)
    try pipe.fileHandleForWriting.close()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Refusal(message: "cannot digest input") }
    return String(decoding: bytes.prefix(64), as: UTF8.self)
}

private func trial() throws {
    let args = CommandLine.arguments
    guard args.count == 4 else { throw Refusal(message: "expected directory, client path and trusted index digest") }
    let path = URL(fileURLWithPath: args[1])
    let document = try Data(contentsOf: path.appendingPathComponent("index.json"))
    guard try sha256(document) == args[3] else { throw Refusal(message: "wrong index") }
    let index = try JSONDecoder().decode(SDKLeafIndex.self, from: document)
    let file = SourceFile(name: "Client.swift", source: try String(contentsOfFile: args[2], encoding: .utf8))
    let release = SDKLeafSession.Release(identity: index.identity, module: "CoreGraphics",
        indexSHA256: args[3], features: index.identity.features)
    var chunks: [String: [UInt8]] = [:]
    var digests = [Array(document): args[3]]
    for fn in index.functions {
        let data = try Data(contentsOf: path.appendingPathComponent(fn.bodySHA256))
        let digest = try sha256(data)
        guard digest == fn.bodySHA256 else { throw Refusal(message: "wrong body") }
        chunks[digest] = Array(data)
        digests[Array(data)] = digest
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var reads = 0
    func compile(_ file: SourceFile, _ session: inout SDKLeafSession) throws {
        try session.activate(file, release: release, bytes: Array(document),
            digest: { digests[$0] ?? "" },
            decode: { try JSONDecoder().decode(SDKLeafIndex.self, from: Data($0)) },
            encode: { try Array(encoder.encode($0)) },
            load: { reads += 1; return chunks[$0] ?? [] },
            validateGuest: { guest in
                // An independent runtime check follows in the trial. This
                // gate also catches an accidentally synthesized implementation.
                for body in chunks.values where Data(guest).range(of: Data(body)) == nil {
                    throw Refusal(message: "missing original code")
                }
            })
    }
    var session = SDKLeafSession()
    try compile(file, &session)
    let original = try require(session.active)
    precondition(reads == chunks.count)
    let invalid = SourceFile(name: file.name, source: file.source + "\n}")
    do {
        try compile(invalid, &session)
        throw Refusal(message: "accepted stray brace")
    } catch is CompilerDiagnostic {}
    precondition(session.active == original)

    let changed = SourceFile(name: file.name, source: file.source.replacingOccurrences(
        of: "offsetBy(dx: x, dy: y)", with: "offsetBy(dx: y, dy: x)"))
    try compile(changed, &session)
    let edited = try require(session.active)
    precondition(edited != original && reads == chunks.count)
    try compile(file, &session)
    precondition(session.active == original && reads == chunks.count)
    var fresh = SDKLeafSession()
    try compile(changed, &fresh)
    precondition(fresh.active == edited && reads == 2 * chunks.count)
    try changed.source.write(toFile: "Edited.swift", atomically: true, encoding: .utf8)
    try Data(original).write(to: URL(fileURLWithPath: "client.wasm"), options: .atomic)
    try Data(edited).write(to: URL(fileURLWithPath: "edited.wasm"), options: .atomic)
    print("Original and edited guest sizes", original.count, edited.count)
    print("Recovered after invalid edit, reused", chunks.count, "bodies, matched a fresh link and restored bytes")
}

private func require(_ image: [UInt8]?) throws -> [UInt8] {
    guard let image else { throw Refusal(message: "missing guest") }
    return image
}

do { try trial() }
catch {
    FileHandle.standardError.write(Data("Trial failed: \(error)\n".utf8))
    exit(1)
}
