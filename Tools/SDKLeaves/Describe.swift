// Offline only. The inputs are produced together from the pinned SDK in
// a fresh directory. Derive signatures from stock calls, never from names.
import Foundation

private typealias Index = SDKLeafIndex
private typealias Lane = Index.Lane
private typealias Bad = InvalidObject

private func read(_ path: String) throws -> String {
    try String(contentsOfFile: path, encoding: .utf8)
}

private func run(_ command: [String], input: Data? = nil) throws -> Data {
    let task = Process(), output = Pipe(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = command
    task.standardOutput = output
    task.standardInput = pipe
    try task.run()
    if let input { try pipe.fileHandleForWriting.write(contentsOf: input) }
    try pipe.fileHandleForWriting.close()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Bad("failed \(command[0])") }
    return result
}

private func digest(_ bytes: Data) throws -> String {
    let result = try run(["shasum", "-a", "256"], input: bytes)
    let value = String(decoding: result.prefix(64), as: UTF8.self)
    guard value.count == 64, value.allSatisfy(\.isHexDigit) else { throw Bad("digest failed") }
    return value
}

private struct Graph: Decodable {
    struct Module: Decodable {
        struct Platform: Decodable { let architecture: String }
        let name: String
        let platform: Platform
    }
    struct Symbol: Decodable {
        struct ID: Decodable { let precise: String }
        struct Kind: Decodable { let identifier: String }
        struct Fragment: Decodable {
            let kind, spelling: String
            let preciseIdentifier: String?
        }
        struct Signature: Decodable {
            struct Parameter: Decodable { let declarationFragments: [Fragment] }
            let parameters: [Parameter]?
            let returns: [Fragment]?
        }
        let identifier: ID
        let kind: Kind
        let accessLevel: String
        let pathComponents: [String]
        let declarationFragments: [Fragment]?
        let functionSignature: Signature?
        let availability: [Availability]?
        struct Availability: Decodable {}
    }
    let module: Module
    let symbols: [Symbol]
}

private func layouts(_ output: String, graph: Graph) throws -> [Index.Record] {
    var result: [Index.Record] = []
    for line in output.split(separator: "\n") {
        let p = line.split(separator: " ").map(String.init)
        if p.first == "sample" { break }
        if p.count == 5, p[0] == "record", let size = Int(p[2]), let stride = Int(p[3]),
           let alignment = Int(p[4]), size == stride, alignment == 8, (8...64).contains(size),
           p[1].hasPrefix(graph.module.name + "."), !result.contains(where: { $0.name == p[1] }) {
            result.append(.init(name: p[1], size: size, stride: stride, alignment: alignment, fields: []))
        } else if p.count == 4, p[0] == "field", let offset = Int(p[3]), let last = result.last,
                  let name = last.name.split(separator: ".").last,
                  graph.symbols.contains(where: {
                      $0.accessLevel == "public" && $0.pathComponents == [String(name), p[1]]
                  }) {
            result[result.count - 1].fields.append(.init(name: p[1], type: p[2], offset: offset))
        } else { throw Bad("unsupported layout evidence \(line)") }
    }
    return result
}

private struct Probe {
    let graph: Graph
    let object: SDKObject
    let records: [Index.Record]
    let assembly: String
    let member: String

    func paths(_ type: String, depth: Int = 0) throws -> [[String]] {
        if type == "Swift.Double" { return [[]] }
        guard depth < 4, let record = records.first(where: { $0.name == type }) else {
            throw Bad("unknown or recursive type \(type)")
        }
        var result: [[String]] = []
        for field in record.fields {
            guard field.offset == 8 * result.count else { throw Bad("non-contiguous layout") }
            result += try paths(field.type, depth: depth + 1).map { [field.name] + $0 }
            guard result.count <= 8 else { throw Bad("oversized record") }
        }
        guard result.count * 8 == record.size else { throw Bad("record size mismatch") }
        return result
    }

    func qualified(_ fragments: [Graph.Symbol.Fragment]) throws -> String {
        guard let last = fragments.last, last.kind == "typeIdentifier", let id = last.preciseIdentifier,
              fragments.filter({ $0.kind == "typeIdentifier" }).count == 1 else { throw Bad("compound type") }
        if id == "s:Sb" { return "Swift.Bool" }
        guard graph.symbols.contains(where: {
            $0.identifier.precise == id && $0.pathComponents == [last.spelling] &&
            $0.kind.identifier == "swift.struct" && $0.accessLevel == "public"
        }) else { throw Bad("external parameter type") }
        return graph.module.name + "." + last.spelling
    }

    func describe(_ line: String, directory: URL) throws -> Index.Function {
        // Restrict the probe IR to direct calls with a permutation of
        // the wrapper's scalar inputs. Any other IR needs a new proof.
        let parts = line.components(separatedBy: "call swiftcc ")
        guard parts.count == 2 else { throw Bad("expected a single swiftcc call") }
        let call = parts[1].components(separatedBy: "\"")
        guard call.count == 3, call[1].hasPrefix("$s"), call[2].hasPrefix("("), call[2].hasSuffix(")")
        else { throw Bad("unsupported IR call") }
        let symbol = call[1], id = "s:" + symbol.dropFirst(2)
        let matches = graph.symbols.filter { $0.identifier.precise == id }
        guard matches.count == 1, let decl = matches.first, decl.accessLevel == "public",
              decl.availability == nil, let signature = decl.functionSignature, let params = signature.parameters,
              let returns = signature.returns,
              let title = decl.pathComponents.last, let open = title.firstIndex(of: "("), title.last == ")",
              decl.declarationFragments?.first?.spelling == "func" else { throw Bad("unsupported declaration \(id)") }
        let receiver: String?
        switch (decl.kind.identifier, decl.pathComponents.count) {
        case ("swift.method", 2): receiver = graph.module.name + "." + decl.pathComponents[0]
        case ("swift.func", 1): receiver = nil
        default: throw Bad("unsupported function kind")
        }
        let labels = title[title.index(after: open)...].dropLast().split(separator: ":").map(String.init)
        guard labels.count == params.count else { throw Bad("label mismatch") }
        let parameters = try zip(labels, params).map {
            try Index.Parameter(label: $0.0, type: qualified($0.1.declarationFragments))
        }
        let type = try qualified(returns)
        var inputs: [Lane] = []
        if let receiver { inputs = try paths(receiver).map { Lane(role: .receiver, path: $0) } }
        for (i, parameter) in parameters.enumerated() {
            inputs += try paths(parameter.type).map { Lane(role: .argument, argument: i, path: $0) }
        }
        var arguments: [Lane] = []
        let result: Index.Result
        if type == "Swift.Bool", call[0] == "i1 @" {
            result = .init(kind: .direct, type: type, offsets: [])
        } else {
            // The wasm32 LLVM layout used here gives consecutive doubles
            // eight-byte alignment. Never substitute Swift field offsets.
            let fields = call[0].dropFirst(2).dropLast(4).components(separatedBy: ", ")
            guard call[0].hasPrefix("{ "), call[0].hasSuffix(" } @"), fields.count > 1,
                  fields.allSatisfy({ $0 == "double" }), try paths(type).count == fields.count
            else { throw Bad("unsupported IR result \(call[0])") }
            arguments.append(Lane(role: .resultAddress))
            result = .init(kind: .lowered, type: type, offsets: fields.indices.map { 8 * $0 })
        }
        let operands = call[2].dropFirst().dropLast().components(separatedBy: ", ")
        guard operands.count == inputs.count else { throw Bad("unexpected hidden arguments") }
        var seen = Set<Int>()
        for operand in operands {
            guard operand.hasPrefix("double %"), let index = Int(operand.dropFirst(8)),
                  inputs.indices.contains(index), seen.insert(index).inserted else { throw Bad("unsupported operand \(operand)") }
            arguments.append(inputs[index])
        }
        arguments += [Lane(role: .context, used: false), Lane(role: .error, used: false)]
        let fn = try object.leaf(symbol)
        let direct = result.kind == .direct
        let wasm = "(" + arguments.map(\.type).joined(separator: ", ") + ") -> " + (direct ? "(i32)" : "()")
        guard assembly.contains(".functype\t\(symbol) \(wasm)\n"),
              fn.parameters == arguments.map({ $0.type == "f64" ? 0x7c : 0x7f }),
              fn.results == (direct ? [0x7f] : []) else { throw Bad("Wasm type mismatch \(symbol)") }
        try SDKLeafCheck.check(fn.body, inputs: inputs.count, resultFields: result.offsets.count)
        let bytes = Data(fn.body), hash = try digest(bytes)
        try bytes.write(to: directory.appendingPathComponent(hash), options: .atomic)
        return .init(id: id, name: String(title[..<open]), receiver: receiver, parameters: parameters,
                     symbol: symbol, member: member, bodySHA256: hash, arguments: arguments, result: result)
    }
}

@main
struct Describe {
    static func main() {
        do { try generate() } catch {
            FileHandle.standardError.write(Data("SDK index: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func generate() throws {
        guard CommandLine.arguments.count == 3 else { throw Bad("expected WASI library path and new output directory") }
        let version = try String(decoding: run(["swiftc", "--version"]), as: UTF8.self)
        guard version.contains("swift-6.4.2-RELEASE") else { throw Bad("expected Swift 6.4.2 release") }
        let sdk = URL(fileURLWithPath: CommandLine.arguments[1])
        let out = URL(fileURLWithPath: CommandLine.arguments[2])
        let archive = sdk.appendingPathComponent("libCoreGraphics.a")
        let module = sdk.appendingPathComponent("CoreGraphics.swiftmodule/wasm32-unknown-wasip1.swiftmodule")
        let archiveHash = try digest(Data(contentsOf: archive)), moduleHash = try digest(Data(contentsOf: module))
        guard archiveHash == "d3086afa76241869b0877ac835f4418de32d2ddb95bc064db5e330019aeda7b4",
              moduleHash == "df74148242cc5b8aea0155711204df31c45a18a16911e661490de966ee19af19"
        else { throw Bad("unexpected SDK artifacts") }
        let member = "CoreGraphics.o"
        let object = try SDKObject(Array(run(["llvm-ar", "p", archive.path, member])))
        let target = "wasm32-unknown-wasip1"
        let identity = Index.Identity(target: target, swiftRelease: "6.4.2", ownerRelease: "isomer-6.4.2.12",
            ownerRevision: "c4fdf8fba04365e96e466d0917dfb02b2a1b361e", moduleSHA256: moduleHash,
            archiveSHA256: archiveHash, features: object.features)
        let graph = try JSONDecoder().decode(Graph.self, from: Data(read("declarations/CoreGraphics.symbols.json").utf8))
        let ir = try read("leaf.ll")
        guard graph.module.name == "CoreGraphics", graph.module.platform.architecture == "wasm32",
              ir.contains("target triple = \"\(target)\""),
              ir.contains("target datalayout = \"e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-i128:128-n32:64-S128-ni:1:10:20\"")
        else { throw Bad("unexpected target") }
        let probe = try Probe(graph: graph, object: object, records: layouts(read("stock.txt"), graph: graph),
                              assembly: read("leaf.s"), member: member)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        let calls = ir.components(separatedBy: "\n").filter { $0.contains("call swiftcc ") }
        let functions = try calls.map { try probe.describe($0, directory: out) }.sorted { $0.id < $1.id }
        guard functions.count == 3, Set(functions.map(\.id)).count == functions.count else {
            throw Bad("incomplete probe")
        }
        let index = Index(format: 1, module: graph.module.name, identity: identity, records: probe.records, functions: functions)
        try index.validate(identity: identity)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(index)
        try bytes.write(to: out.appendingPathComponent("index.json"), options: .atomic)
        print("\(functions.count) functions, \(bytes.count) bytes, SHA-256 \(try digest(bytes))")
    }
}
