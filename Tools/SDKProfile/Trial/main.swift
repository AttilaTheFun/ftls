// Private native test driver. Only the offline host handles files,
// hashes or process launch. The FTLS library receives bytes in memory.
import Foundation
import FTLSCore
@testable import FTLS

typealias Index = SDKProfileIndex

struct Declarations: Decodable {
    let target, language, abi, module: String
    let layouts: [Index.Layout]
    let declarations: [Index.Declaration]
}
enum Failure: Error { case usage, hash, base, pin, expectedDiagnostic, activation }

func read(_ path: String) throws -> [UInt8] { Array(try Data(contentsOf: URL(fileURLWithPath: path))) }

func write(_ bytes: [UInt8], _ path: String) throws {
    try Data(bytes).write(to: URL(fileURLWithPath: path), options: .atomic)
}

func sha256(_ bytes: [UInt8]) throws -> String {
    let task = Process(), input = Pipe(), output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["shasum", "-a", "256"]
    task.standardInput = input
    task.standardOutput = output
    try task.run()
    try input.fileHandleForWriting.write(contentsOf: Data(bytes))
    try input.fileHandleForWriting.close()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Failure.hash }
    return String(decoding: result.prefix(64), as: UTF8.self)
}

func validateBase(_ bytes: [UInt8]) throws {
    let task = Process(), input = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["node", "-e", """
        const m = new WebAssembly.Module(require('fs').readFileSync(0))
        if (WebAssembly.Module.imports(m).length) process.exit(1)
        """]
    task.standardInput = input
    try task.run()
    try input.fileHandleForWriting.write(contentsOf: Data(bytes))
    try input.fileHandleForWriting.close()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Failure.base }
}

func encode<T: Encodable>(_ value: T) throws -> [UInt8] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return Array(try encoder.encode(value))
}

func prepare(_ directory: String, _ bytes: [UInt8]) throws -> Index {
    let source = try read(directory + "/Declarations.json")
    let d = try JSONDecoder().decode(Declarations.self, from: Data(source))
    try validateBase(bytes)
    let base = try SDKBaseExports(bytes)
    let page = 65536
    let index = Index(target: d.target, language: d.language, abi: d.abi, module: d.module,
        baseSHA256: try sha256(bytes), memory: base.memoryName, table: base.tableName,
        pages: base.pages, maximumPages: base.maximumPages, tableStart: base.tableStart,
        dataStart: base.pages * page, dataBytes: page, layouts: d.layouts, declarations: d.declarations)
    try write(encode(index), "profile.json")
    return index
}

struct Report: Encodable {
    let profile, digest, entry, memory: String
    let functions: [String]
    let start, end, tableStart: Int
}

func compare(_ profile: SDKProfile, _ directory: String) throws {
    let index = profile.index
    let range = index.dataStart..<(index.dataStart + index.dataBytes)
    var previous: SDKProfile.Client?
    for name in ["Initial", "Edited", "Broken", "Raw"] {
        let file = name + ".swift"
        let source = try String(contentsOfFile: directory + "/Samples/" + file, encoding: .utf8)
        let saved = previous
        do {
            let candidate = try profile.compile(SourceFile(name: file, source: source))
            if name == "Broken" { throw Failure.expectedDiagnostic }
            let c = candidate.client
            try candidate.validate(c, reserved: range, tableStart: index.tableStart)
            guard previous?.bytes != c.bytes else { throw Failure.activation }
            let report = Report(profile: c.profile, digest: try sha256(c.bytes), entry: c.entry,
                memory: c.memory, functions: c.functions.map(\.symbol),
                start: c.data.lowerBound, end: c.data.upperBound, tableStart: c.table.lowerBound)
            try write(c.bytes, name + ".wasm")
            try write(encode(report), name + ".bindings")
            print(name, c.bytes.count, report.digest)
            previous = c
        } catch let diagnostic as CompilerDiagnostic where name == "Broken" {
            guard let saved, saved == previous, diagnostic.message.contains("absent") else {
                throw Failure.activation
            }
            print(diagnostic)
            try write(saved.bytes, "Retained.wasm")
        }
    }
}

func run() throws {
    let args = CommandLine.arguments
    guard args.count == 3 || args.count == 4 else { throw Failure.usage }
    let bytes = try read("build.wasm")
    let packaging = args[1] == "prepare"
    guard packaging ? args.count == 3 : args.count == 4 && args[1] == "check" else { throw Failure.usage }
    if packaging { _ = try prepare(args[2], bytes) }
    let encoded = try read("profile.json")
    let index = try JSONDecoder().decode(Index.self, from: Data(encoded))
    let pin = SDKProfile.Pin(target: index.target, language: index.language, abi: index.abi,
                             baseSHA256: index.baseSHA256, indexSHA256: try sha256(encoded))
    let identity = try pin.fingerprint(sha256: sha256)
    if packaging { print(identity); return }
    guard identity == args[3] else { throw Failure.pin }
    let profile = try SDKProfile(pin: pin, base: bytes, index: encoded, sha256: sha256,
        decode: { try JSONDecoder().decode(Index.self, from: Data($0)) },
        encode: encode, validateBase: validateBase)
    try compare(profile, args[2])
}

do { try run() }
catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
