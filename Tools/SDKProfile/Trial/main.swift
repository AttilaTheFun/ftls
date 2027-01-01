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
    let owned: Index.Owned?
}
enum Failure: Error { case usage, hash, base, pin, expectedDiagnostic, activation }

// Public symbol graph from the pinned one-module import. For this
// profile only top-level nominal initializers and methods are eligible.
struct Graph: Decodable {
    struct Module: Decodable { let name: String }
    struct Symbol: Decodable {
        struct ID: Decodable { let precise: String }
        struct Fragment: Decodable {
            let kind, spelling: String
            let preciseIdentifier: String?
        }
        struct Kind: Decodable { let identifier: String }
        let kind: Kind
        let identifier: ID
        let pathComponents: [String]
        let declarationFragments: [Fragment]?

        var labels: [String]? {
            guard let fragments = declarationFragments else { return nil }
            let text = fragments.map(\.spelling).joined()
            guard !text.contains("="), !text.contains("...") else { return nil }
            let labels = fragments.filter { $0.kind == "externalParam" }.map(\.spelling)
            let suffix = "(" + labels.map { $0 + ":" }.joined() + ")"
            guard pathComponents.last?.hasSuffix(suffix) == true else { return nil }
            return labels
        }
    }

    let module: Module
    let symbols: [Symbol]

    func checkStatics(_ d: Declarations) throws {
        guard let value = d.owned else { return }
        let types = symbols.filter { $0.pathComponents == [value.type] }
        guard module.name == d.module, types.count == 1, types[0].identifier.precise == value.id,
              types[0].kind.identifier == "swift.struct" else { throw Failure.base }
        if let m = value.method {
            let all = symbols.filter {
                $0.pathComponents.count == 2 && $0.pathComponents[0] == value.type &&
                ($0.pathComponents[1] == m.name || $0.pathComponents[1].hasPrefix(m.name + "("))
            }
            let nested = [value.type, m.enumName]
            let cases = symbols.filter { $0.pathComponents == nested + [m.caseName] }
            let enums = symbols.filter { $0.pathComponents == nested }
            guard all.count == 1, all[0].kind.identifier == "swift.method",
                  all[0].identifier.precise == m.id, all[0].labels == ["_", m.label],
                  let fragments = all[0].declarationFragments,
                  fragments.filter({ $0.kind == "typeIdentifier" }).map(\.preciseIdentifier)
                    == [value.id, m.enumID, "s:Sf", value.id],
                  fragments.map(\.spelling).joined() ==
                    "func \(m.name)(_ finish: \(value.type).\(m.enumName), \(m.label): Float) -> \(value.type)",
                  enums.count == 1, enums[0].kind.identifier == "swift.enum",
                  enums[0].identifier.precise == m.enumID,
                  cases.count == 1, cases[0].identifier.precise == m.caseID,
                  cases[0].declarationFragments?.map(\.spelling).joined() == "case \(m.caseName)"
            else { throw Failure.base }
        }
        for property in value.properties {
            let graph: Graph
            if property.module == module.name {
                graph = self
            } else {
                let path = "graphs/\(property.module)@\(module.name).symbols.json"
                graph = try JSONDecoder().decode(Graph.self, from: Data(read(path)))
                guard !symbols.contains(where: { $0.pathComponents == [value.type, property.name] })
                else { throw Failure.base }
            }
            let matches = graph.symbols.filter { $0.pathComponents == [value.type, property.name] }
            guard graph.module.name == property.module, matches.count == 1,
                  matches[0].identifier.precise == property.id, matches[0].kind.identifier == "swift.type.property",
                  let parts = matches[0].declarationFragments,
                  parts.map(\.spelling).joined() == "static let \(property.name): \(value.type)",
                  parts.last?.preciseIdentifier == value.id else { throw Failure.base }
        }
    }

    func families(_ d: Declarations) throws -> [Index.Family] {
        guard module.name == d.module else { throw Failure.base }
        var result: [Index.Family] = []
        for declaration in d.declarations {
            let name = declaration.name, receiver = declaration.receiver
            if result.contains(where: { $0.name == name && $0.receiver == receiver }) { continue }
            let owner = receiver ?? name
            let member = receiver == nil ? "init" : name
            let all = symbols.filter { symbol in
                let path = symbol.pathComponents
                if receiver == nil, path.count == 1, path[0].hasPrefix(name + "(") {
                    return true // A global overload can compete with construction.
                }
                return path.count == 2 && path[0] == owner &&
                    (path[1] == member || path[1].hasPrefix(member + "("))
            }
            let entries = all.map { Index.Overload(id: $0.identifier.precise, labels: $0.labels) }
            result.append(.init(name: name, receiver: receiver, count: all.count,
                                members: entries.sorted { $0.id < $1.id }))
        }
        return result
    }
}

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

func callbackIndex() throws -> Index.Callbacks {
    let graph = try JSONDecoder().decode(Graph.self, from: Data(read("graphs/CallbackProbe.symbols.json")))
    guard graph.module.name == "CallbackProbe" else { throw Failure.base }
    let calls = try graph.symbols.map { symbol -> Index.Callbacks.Call in
        guard symbol.kind.identifier == "swift.func", symbol.pathComponents.count == 1,
              let path = symbol.pathComponents.first, path.hasSuffix("(_:)"),
              let fragments = symbol.declarationFragments,
              fragments.filter({ $0.kind == "typeIdentifier" }).map(\.preciseIdentifier)
                == ["s:11ShakerScene4NodeV", "s:11ShakerScene4NodeV"] else { throw Failure.base }
        let name = String(path.dropLast(4))
        let adapter = ["once", "zero", "twice"].contains(name) ? "probe_" + name : nil
        return .init(name: name, id: symbol.identifier.precise,
                     declaration: fragments.map(\.spelling).joined(), adapter: adapter,
                     effect: fragments.compactMap {
                         SDKProfileFamilies.modifier(kind: $0.kind, spelling: $0.spelling)
                     }.first)
    }
    return .init(module: graph.module.name, calls: calls.sorted { $0.id < $1.id },
                 leaf: "probe_leaf", drop: "probe_drop", resultStride: 4)
}

func generatedIndex(_ directory: String) throws -> SDKProfileFamilies {
    var families = try JSONDecoder().decode(SDKProfileFamilies.self, from: Data(read("families.json")))
    let reviewed = try String(contentsOfFile: directory + "/Generate/Graph.sha256", encoding: .utf8)
    guard reviewed == families.graph + "\n" else { throw Failure.pin }
    // Only the trusted offline producer measures layout. Clients get these
    // values in the index pinned with the digest of this exact provider.
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["node", "-e", """
        const bytes = require("node:fs").readFileSync("build.wasm")
        const b = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports
        b._initialize()
        if (!b.seal()) process.exit(1)
        const slot = b.malloc(32)
        if (!slot) process.exit(1)
        console.log(JSON.stringify(Array.from({length: \(families.values.count)}, (_, i) => {
            const read = op => b.family_value(i, op, slot, slot)
            return {size: read(0), stride: read(1), alignment: read(2)}
        })))
        """]
    task.standardOutput = pipe
    try task.run()
    let result = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Failure.base }
    let layouts = try JSONDecoder().decode([SDKProfileFamilies.Layout].self, from: result)
    guard layouts.count == families.values.count else { throw Failure.base }
    for i in layouts.indices { families.values[i].layout = layouts[i] }
    return families
}

func prepare(_ directory: String, _ bytes: [UInt8], owned: Bool, callbacks: Bool, families: Bool) throws -> Index {
    let source = try read(directory + (owned ? "/Static.json" : "/Declarations.json"))
    let d = try JSONDecoder().decode(Declarations.self, from: Data(source))
    guard owned == (d.owned != nil) else { throw Failure.base }
    try validateBase(bytes)
    let base = try SDKBaseExports(bytes)
    let graph = try JSONDecoder().decode(Graph.self, from: Data(read("graphs/\(d.module).symbols.json")))
    try graph.checkStatics(d)
    let page = 65536
    let abi = base.functions["family_string"] != nil ? "swift-wasm-scene-v1" :
        families ? "swift-wasm-families-v1" : (callbacks ? "swift-wasm-callback-v1" : d.abi)
    let index = Index(target: d.target, language: d.language, abi: abi, module: d.module,
        baseSHA256: try sha256(bytes), memory: base.memoryName, table: base.tableName,
        pages: base.pages, maximumPages: base.maximumPages, tableStart: base.tableStart,
        dataStart: base.pages * page, dataBytes: page, layouts: d.layouts, declarations: d.declarations,
        families: try graph.families(d), owned: d.owned, callbacks: callbacks ? try callbackIndex() : nil,
        generated: families ? try generatedIndex(directory) : nil)
    try write(encode(index), "profile.json")
    return index
}

struct Report: Encodable {
    let profile, digest, entry, memory: String
    let functions: [String]
    let start, end, tableStart: Int
    let borrowedInput: Int?
    var tableEnd: Int?
}

func checkScene(_ profile: SDKProfile) throws {
    let index = profile.index
    let range = index.dataStart..<(index.dataStart + index.dataBytes)
    let grants: Set<String> = ["ShakerScene", "Furniture"]
    let original = try String(contentsOfFile: "Original.swift", encoding: .utf8)
    let moved = try String(contentsOfFile: "Moved.swift", encoding: .utf8)
    func compile(_ source: String, _ allowed: Set<String>) throws -> SDKProfile.Client {
        let candidate = try profile.compileScene(.init(name: "Input.swift", source: source), grants: allowed)
        let c = candidate.client
        try candidate.validate(c, reserved: range, tableStart: index.tableStart)
        return c
    }
    func save(_ name: String, _ c: SDKProfile.Client) throws {
        let report = Report(profile: c.profile, digest: try sha256(c.bytes), entry: c.entry,
            memory: c.memory, functions: c.functions.map(\.symbol),
            start: c.data.lowerBound, end: c.data.upperBound, tableStart: c.table.lowerBound,
            borrowedInput: c.borrowedInput, tableEnd: c.table.upperBound)
        try write(c.bytes, name + ".wasm")
        try write(encode(report), name + ".bindings")
        print(name, c.bytes.count, report.digest)
    }
    let initial = try compile(original, grants)
    try save("Original", initial)
    var active = try compile(moved, grants)
    guard initial.bytes != active.bytes else { throw Failure.activation }
    try save("Moved", active)
    let previous = active
    for (bad, allowed, reason) in [
        (moved.replacingOccurrences(of: ".positioned", with: ".absent"), grants, "absent"),
        (original, ["ShakerScene"], "Furniture"),
        (original.replacingOccurrences(of: ".spruce", with: ".walnut"), grants, "walnut"),
        (original.replacingOccurrences(of: "target:", with: "eye:"), grants, "Camera"),
        (original.replacingOccurrences(of: "1.4, 1.2", with: "1.4"), grants, "three Float"),
        (original.replacingOccurrences(of: ".sun", with: ".sun()"), grants, "sun")
    ] {
        do {
            active = try compile(bad, allowed)
            throw Failure.expectedDiagnostic
        } catch let e as CompilerDiagnostic where e.message.contains(reason) {
            guard active == previous else { throw Failure.activation }
            print(e)
        }
    }
    try save("Kept", active)
    let restored = try compile(original, grants)
    guard restored == initial else { throw Failure.activation }
    try save("Restored", restored)
}

func checkFamilies(_ profile: SDKProfile) throws {
    let index = profile.index
    let range = index.dataStart..<(index.dataStart + index.dataBytes)
    let owner = "Material"
    for (file, member, module) in [("NativeOak", "oak", "ShakerMaterials"),
                                   ("ImportedSpruce", "spruce", "Furniture")] {
        let candidate = try profile.generatedProperty(owner: owner, name: member, imports: [module])
        let c = candidate.client
        try candidate.validate(c, reserved: range, tableStart: index.tableStart)
        let report = Report(profile: c.profile, digest: try sha256(c.bytes), entry: c.entry,
            memory: c.memory, functions: c.functions.map(\.symbol),
            start: c.data.lowerBound, end: c.data.upperBound, tableStart: c.table.lowerBound, borrowedInput: nil)
        try write(c.bytes, file + ".wasm")
        try write(encode(report), file + ".bindings")
        print(file, c.bytes.count, report.digest)
    }
    do {
        _ = try profile.generatedProperty(owner: owner, name: "spruce", imports: ["ShakerMaterials"])
        throw Failure.expectedDiagnostic
    } catch SDKProfile.Failure.invalid("Material.spruce") {}
}

func checkCallbacks(_ profile: SDKProfile) throws {
    let index = profile.index
    let range = index.dataStart..<(index.dataStart + index.dataBytes)
    for (name, expected) in [("escaping", "@escaping"), ("delayed", "@autoclosure"),
                             ("concurrent", "@Sendable"), ("suspended", "async"), ("throwing", "throws")] {
        do {
            _ = try profile.scopedCalls([name])
            throw Failure.expectedDiagnostic
        } catch SDKProfile.Failure.invalid(let reason) where reason == "\(name): \(expected)" {
            print("refused", reason)
        }
    }
    let probes = [("Zero", ["zero"]), ("Once", ["once"]), ("Twice", ["twice"]),
                  ("Nested", ["once", "twice"]), ("Limit", Array(repeating: "once", count: 8)),
                  ("Exhaust", Array(repeating: "twice", count: 6))]
    for (name, chain) in probes {
        let candidate = try profile.scopedCalls(chain)
        let c = candidate.client
        try candidate.validate(c, reserved: range, tableStart: index.tableStart)
        let report = Report(profile: c.profile, digest: try sha256(c.bytes), entry: c.entry,
            memory: c.memory, functions: c.functions.map(\.symbol),
            start: c.data.lowerBound, end: c.data.upperBound, tableStart: c.table.lowerBound,
            borrowedInput: c.borrowedInput, tableEnd: c.table.upperBound)
        try write(c.bytes, name + ".wasm")
        try write(encode(report), name + ".bindings")
        print(name, c.bytes.count, report.digest)
    }
}

func compare(_ profile: SDKProfile, _ directory: String) throws {
    let index = profile.index
    let range = index.dataStart..<(index.dataStart + index.dataBytes)
    var previous: SDKProfile.Client?
    let owned = index.owned != nil
    let rejected = owned ? "Flax" : "Broken"
    let clients = owned ? ["Walnut", "Oak", rejected, "Layer", "EditedLayer", "Coat"]
                        : ["Initial", "Edited", rejected, "Raw"]
    for name in clients {
        let file = name + ".swift"
        let source = try String(contentsOfFile: directory + "/Samples/" + file, encoding: .utf8)
        let saved = previous
        do {
            let candidate = try profile.compile(SourceFile(name: file, source: source))
            if name == rejected { throw Failure.expectedDiagnostic }
            let c = candidate.client
            try candidate.validate(c, reserved: range, tableStart: index.tableStart)
            guard previous?.bytes != c.bytes else { throw Failure.activation }
            let report = Report(profile: c.profile, digest: try sha256(c.bytes), entry: c.entry,
                memory: c.memory, functions: c.functions.map(\.symbol),
                start: c.data.lowerBound, end: c.data.upperBound, tableStart: c.table.lowerBound,
                borrowedInput: c.borrowedInput)
            try write(c.bytes, name + ".wasm")
            try write(encode(report), name + ".bindings")
            print(name, c.bytes.count, report.digest)
            previous = c
        } catch let diagnostic as CompilerDiagnostic where name == rejected {
            guard let saved, saved == previous,
                  diagnostic.message.contains(owned ? "import Furniture" : "absent") else {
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
    let families = args[1] == "prepare-families" || args[1] == "prepare-scene"
    let callbacks = families || args[1] == "prepare-callbacks"
    let packaging = args[1] == "prepare" || args[1] == "prepare-static" || callbacks
    guard packaging ? args.count == 3 : args.count == 4 && args[1] == "check" else { throw Failure.usage }
    if packaging { _ = try prepare(args[2], bytes, owned: args[1] != "prepare", callbacks: callbacks, families: families) }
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
    if index.callbacks != nil { try checkCallbacks(profile) }
    if index.generated != nil { try checkFamilies(profile) }
    if index.abi == "swift-wasm-scene-v1" { try checkScene(profile) }
}

do { try run() }
catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
