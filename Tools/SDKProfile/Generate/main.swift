// Offline only. Run via Build.swift --families in a new directory.
import Foundation

typealias Index = SDKProfileFamilies
typealias Parameter = Index.Parameter

struct Graph: Decodable {
    struct Module: Decodable { let name: String }
    struct Link: Decodable { let kind, source, target: String }
    struct Symbol: Decodable {
        struct ID: Decodable { let precise: String }
        struct Kind: Decodable { let identifier: String }
        struct Fragment: Decodable { let kind, spelling: String; let preciseIdentifier: String? }
        let kind: Kind
        let identifier: ID
        let pathComponents: [String]
        let declarationFragments: [Fragment]
    }
    let module: Module
    let symbols: [Symbol]
    let relationships: [Link]
}

struct Row: Codable {
    let module, kind, owner, name: String
    var id: String
    var declaration: String
    var modifiers: [String]
    let identifiers: [String]
    var inherited: Bool { id.contains("::SYNTHESIZED::") }

    init(_ symbol: Graph.Symbol, _ module: String) {
        self.module = module
        id = symbol.identifier.precise
        kind = symbol.kind.identifier
        owner = symbol.pathComponents.dropLast().joined(separator: ".")
        name = String(symbol.pathComponents.last!.prefix { $0 != "(" })
        modifiers = symbol.declarationFragments.compactMap {
            Index.modifier(kind: $0.kind, spelling: $0.spelling)
        }
        declaration = symbol.declarationFragments.map(\.spelling).joined()
        identifiers = symbol.declarationFragments.compactMap(\.preciseIdentifier)
    }
}

struct Refusal: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

func require(_ condition: Bool, _ reason: String) throws {
    if !condition { throw Refusal(reason) }
}

func canonical<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}

func digest(_ data: Data) throws -> String {
    let p = Process(), input = Pipe(), output = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["shasum", "-a", "256"]
    p.standardInput = input
    p.standardOutput = output
    try p.run()
    try input.fileHandleForWriting.write(contentsOf: data)
    try input.fileHandleForWriting.close()
    let line = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    try require(p.terminationStatus == 0 && line.count >= 64, "graph digest")
    return String(decoding: line.prefix(64), as: UTF8.self)
}

struct Inventory: Codable {
    var rows: [Row] = []
    var models: [String] = []

    init() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: "graphs").sorted()
        for file in files where file.hasSuffix(".symbols.json") && file != "CallbackProbe.symbols.json" {
            let graph = try JSONDecoder().decode(Graph.self, from: Data(contentsOf: URL(fileURLWithPath: "graphs/" + file)))
            let module = graph.module.name
            rows += graph.symbols.map { Row($0, module) }
            for link in graph.relationships where link.kind == "conformsTo" && link.target == "s:11ShakerScene5ModelP" {
                models.append(link.source)
            }
        }
        rows.sort { ($0.module, $0.id) < ($1.module, $1.id) }
        models.sort()
        try require(Set(rows.map(\.id)).count == rows.count, "duplicate symbol")
    }

    // Check every overload, including declarations this generator refuses.
    // The complete graph is pinned before generating any Swift source.
    func check(_ expected: String) throws {
        let actual = try digest(canonical(self))
        try require(actual == expected, "SDK declarations changed. Review graph \(actual)")
    }

    func testChanges(_ pin: String) throws {
        guard let i = rows.firstIndex(where: { $0.declaration.contains("lit: Bool = true") }),
              let j = rows.firstIndex(where: { $0.declaration.contains("func positioned(") })
        else { throw Refusal("missing drift controls") }
        for change in ["overload", "default", "effect"] {
            var changed = self
            switch change {
            case "overload":
                let row = rows[j]
                var extra = row
                extra.id += ".another"
                extra.declaration = "func positioned(_ point: Point2) -> Node"
                changed.rows.insert(extra, at: j)
            case "default":
                changed.rows[i].declaration = rows[i].declaration.replacing("= true", with: "= false")
            default:
                changed.rows[j].modifiers.append("async")
                changed.rows[j].declaration = rows[j].declaration.replacing(" -> ", with: " async -> ")
            }
            do { try changed.check(pin) }
            catch let error as Refusal where error.reason.hasPrefix("SDK declarations changed") { continue }
            throw Refusal("accepted " + change)
        }
    }
}

// Review value representations and calling conventions, never individual
// enum ordinals or a per-method Swift calling convention. Swift owns those.
let values: Set<String> = [
    "Float", "Bool", "Int", "String", "Vector3", "Quaternion", "Transform", "Bounds",
    "Material", "Material.Pattern", "Material.Finish", "Material.Layer", "Surface",
    "Light", "Light.Kind", "Camera", "Geometry", "EnvironmentMap", "Node", "Scene",
    "Chair", "FloorLamp", "Cushion", "CoffeeTable", "Sofa", "Vase", "[Node]"
]
let builder = "() -> [Node]"

func parameters(_ text: String) throws -> [Parameter] {
    if text.isEmpty { return [] }
    var fields: [String] = [], part = "", depth = 0
    for c in text {
        if "([{".contains(c) { depth += 1 }
        if ")]}".contains(c) { depth -= 1 }
        if depth == 0 && c == "," {
            fields.append(part)
            part = ""
        } else { part.append(c) }
    }
    fields.append(part)
    try require(depth == 0 && fields.count <= 8, "parameter shape")
    return try fields.map { field in
        let halves = field.components(separatedBy: ": ")
        try require(halves.count == 2, "parameter shape")
        let lhs = halves[0].split(separator: " ").map(String.init)
        let rhs = halves[1].components(separatedBy: " = ")
        let callback = lhs.first == "@SceneBuilder"
        let names = callback ? Array(lhs.dropFirst()) : lhs
        try require((1...2).contains(names.count) && rhs.count <= 2, "parameter shape")
        let type = rhs[0]
        if callback {
            try require(type == builder, "callback type")
        } else {
            let unwrapped = type.hasSuffix("?") ? String(type.dropLast()) : type
            try require(values.contains(unwrapped), "parameter type")
        }
        return Parameter(label: names[0], type: type, hasDefault: rhs.count == 2)
    }
}


struct Generator {
    let models: [String]
    var entries: [Index.Entry] = []
    var source = ""
    var symbols: [String] = []

    mutating func add(_ r: Row) throws {
        let d = r.declaration
        let result: String, args: [Parameter], receivers: [String?]
        if let first = r.modifiers.first { throw Refusal(first) }
        if r.owner == "SceneBuilder" && r.kind == "swift.type.method" {
            switch d {
            case "static func buildExpression<M>(_ value: M) -> [Node] where M : Model":
                for type in models {
                    emit(r, nil, [Parameter(label: "_", type: type, hasDefault: false)], "[Node]")
                }
            case "static func buildExpression(_ values: [Node]) -> [Node]":
                emit(r, nil, [Parameter(label: "_", type: "[Node]", hasDefault: false)], "[Node]")
            case "static func buildBlock(_ values: [Node]...) -> [Node]":
                for n in 0...8 {
                    emit(r, nil, Array(repeating: Parameter(label: "_", type: "[Node]", hasDefault: false),
                                       count: n), "[Node]")
                }
            default: throw Refusal("builder control flow")
            }
            return
        }
        try require(["swift.init", "swift.type.property", "swift.method", "swift.enum.case"].contains(r.kind),
                    "declaration kind")
        try require(values.contains(r.owner) || r.owner == "Model", "owner type")
        receivers = r.kind == "swift.method" ? (r.owner == "Model" ? models.map(Optional.some) : [r.owner]) : [nil]
        if r.kind == "swift.type.property" {
            try require(d == "static let \(r.name): \(r.owner)", "property form")
            args = []
            result = r.owner
        } else if r.kind == "swift.enum.case" && d == "case " + r.name {
            args = []
            result = r.owner
        } else {
            guard let left = d.firstIndex(of: "("), let right = d.lastIndex(of: ")"), left < right else {
                throw Refusal("call form")
            }
            let prefix = String(d[..<left]), suffix = String(d[d.index(after: right)...])
            if r.kind == "swift.method" {
                try require(prefix == "func " + r.name && suffix.hasPrefix(" -> "), "method form")
                result = String(suffix.dropFirst(4))
                try require(values.contains(result), "result type")
            } else {
                try require(suffix.isEmpty && prefix == (r.kind == "swift.init" ? "init" : "case " + r.name),
                            "constructor form")
                result = r.owner
            }
            args = try parameters(String(d[d.index(after: left)..<right]))
            try require(args.filter(\.hasDefault).count <= 6, "default combinations")
            try require(args.filter { $0.type == builder }.count <= 1, "callback type")
        }
        for receiver in receivers { emit(r, receiver, args, result) }
    }

    mutating func emit(_ r: Row, _ receiver: String?, _ args: [Parameter], _ result: String) {
        let symbol = "family_\(entries.count)"
        let call: String
        if let receiver { call = "read(args, 0, \(receiver).self).\(r.name)" }
        else if r.kind == "swift.init" { call = r.owner }
        else { call = r.owner + "." + r.name }
        let plain = r.kind == "swift.type.property" || (r.kind == "swift.enum.case" && args.isEmpty)
        source += """
            @_cdecl("\(symbol)")
            public func \(symbol)(_ out: UnsafeMutableRawPointer, _ args: Slots, _ mask: Int32,
                                  _ fn: Indirect?, _ ticket: UInt32) {
                let value: \(result)
                switch mask {

            """
        // Omitted arguments are omitted in the typed call too. The stock
        // compiler supplies actual defaults, including nested expressions.
        for mask in 0..<(1 << args.count) {
            var parts: [String] = []
            var valid = true
            for (i, arg) in args.enumerated() {
                if mask & (1 << i) == 0 {
                    if !arg.hasDefault { valid = false }
                    continue
                }
                let slot = receiver == nil ? i : i + 1
                var part = arg.label == "_" ? "" : arg.label + ": "
                if arg.type == builder { part += "{ return nodes(fn!, ticket) }" }
                else {
                    let type = arg.type.hasSuffix("?") ? String(arg.type.dropLast()) : arg.type
                    part += "read(args, \(slot), \(type).self)"
                }
                parts.append(part)
            }
            if valid {
                let suffix = plain ? "" : "(" + parts.joined(separator: ", ") + ")"
                source += "    case \(mask): value = \(call)\(suffix)\n"
            }
        }
        source += """
                default: preconditionFailure()
                }
                initialize(out, value)
            }

            """
        symbols.append(symbol)
        entries.append(.init(module: r.module, owner: r.owner, id: r.id, name: r.name, kind: r.kind,
                             receiver: receiver, parameters: args, result: result, symbol: symbol))
    }
}

let prelude = """
    import Furniture
    import ShakerScene
    import ShakerMaterials
    import ShakerGeometry
    public typealias Slots = UnsafePointer<UnsafeRawPointer?>
    public typealias Indirect = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void

    private func read<T>(_ slots: Slots, _ i: Int, _ type: T.Type) -> T {
        slots[i]!.assumingMemoryBound(to: type).pointee
    }
    private func initialize<T>(_ out: UnsafeMutableRawPointer, _ value: T) {
        out.initializeMemory(as: T.self, repeating: value, count: 1)
    }
    private func nodes(_ fn: Indirect, _ ticket: UInt32) -> [Node] {
        withUnsafeTemporaryAllocation(of: [Node].self, capacity: 1) { storage in
            let p = storage.baseAddress!
            fn(p, ticket)
            return p.move()
        }
    }
    private func operation<T>(_ type: T.Type, _ op: Int32, _ dst: UnsafeMutableRawPointer,
                              _ src: UnsafeMutableRawPointer) -> Int {
        switch op {
        case 0: return MemoryLayout<T>.size
        case 1: return MemoryLayout<T>.stride
        case 2: return MemoryLayout<T>.alignment
        case 3: initialize(dst, src.assumingMemoryBound(to: type).pointee)
        case 4: dst.moveInitializeMemory(as: type, from: src.assumingMemoryBound(to: type), count: 1)
        case 5: dst.assumingMemoryBound(to: type).deinitialize(count: 1)
        default: preconditionFailure()
        }
        return 0
    }
    @_cdecl("family_value")
    public func family_value(_ tag: Int32, _ op: Int32, _ dst: UnsafeMutableRawPointer,
                             _ src: UnsafeMutableRawPointer) -> Int {
        switch tag {

    """


func generate(_ inventory: Inventory, _ pin: String) throws {
    try inventory.check(pin)
    try inventory.testChanges(pin)
    let direct = inventory.rows.filter { !$0.inherited }
    var types = ["Float": "s:Sf", "Bool": "s:Sb", "Int": "s:Si", "String": "s:SS",
                 "[Node]": "s:Say11ShakerScene4NodeVG"]
    for row in direct where ["swift.struct", "swift.enum", "swift.typealias"].contains(row.kind) {
        let name = row.owner.isEmpty ? row.name : row.owner + "." + row.name
        guard values.contains(name) else { continue }
        try require(types.updateValue(row.id, forKey: name) == nil, "duplicate type")
    }
    try require(Set(types.keys) == values, "missing SDK types")
    let models = types.keys.filter { inventory.models.contains(types[$0]!) }.sorted()
    try require(models.count == inventory.models.count, "unknown Model conformance")
    let valueList = types.keys.sorted().map { Index.Value(name: $0, id: types[$0]!) }
    var generator = Generator(models: models)
    let prefix = String(prelude[..<prelude.range(of: "private func operation")!.lowerBound])
    generator.source = prelude
    for (i, type) in valueList.enumerated() {
        generator.source += "    case \(i): return operation(\(type.name).self, op, dst, src)\n"
    }
    generator.source += "    default: preconditionFailure()\n    }\n}\n"
    try generator.source.write(toFile: "ValueBindings.swift", atomically: true, encoding: .utf8)
    var coverage = "", report = ""
    let modules = Set(direct.map(\.module)).sorted()
    for module in modules {
        generator.source = prefix
        var counts = [String: Int]()
        let rows = direct.filter { $0.module == module }
        let inherited = inventory.rows.filter { $0.module == module && $0.inherited }.count
        for row in rows {
            let outcome: String
            do {
                try generator.add(row)
                outcome = "supported"
            } catch let refusal as Refusal { outcome = refusal.reason }
            counts[outcome, default: 0] += 1
            coverage += [module, row.id, outcome, row.declaration].joined(separator: "\t") + "\n"
        }
        try generator.source.write(toFile: module + "Bindings.swift", atomically: true, encoding: .utf8)
        let summary = counts.keys.sorted().map { "\($0) \(counts[$0]!)" }.joined(separator: ", ")
        report += "\(module) \(rows.count) direct, \(inherited) synthesized. \(summary)\n"
    }
    let index = Index(graph: pin, values: valueList, entries: generator.entries)
    try canonical(index).write(to: URL(fileURLWithPath: "families.json"))
    try coverage.write(toFile: "coverage.tsv", atomically: true, encoding: .utf8)
    try report.write(toFile: "coverage.txt", atomically: true, encoding: .utf8)
    print(report + "\(generator.symbols.count) typed bindings")
}

do {
    try require(CommandLine.arguments.count == 2, "expected SDK inventory pin")
    let pin = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    try generate(Inventory(), pin)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
