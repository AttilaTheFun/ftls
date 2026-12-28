import FTLSCore

/// Frozen records of Int, Int?, Bool and String. Small integer layouts have a
/// direct ABI. Larger records containing Strings use an indirect result.
struct WordRecord: Codable, Equatable, Sendable {
    let name: String
    let fields: [String]
    let mutable: UInt8
    let optional: UInt8
    let parameters: [Int]
    let managed: Managed?
    let coding: [Coding]
    let sendable: Bool
    let hashable: Bool
    let equatable: Bool

    struct Managed: Codable, Equatable, Sendable {
        let strings: UInt8
        let booleans: UInt8
        let defaults: UInt8
        let trueDefaults: UInt8
    }

    struct Coding: Codable, Equatable, Sendable {
        let index: Int
        let key: String?
        let decodeDefault: Bool
        let value: Int?
    }

    var strings: UInt8 { managed?.strings ?? 0 }
    var booleans: UInt8 { managed?.booleans ?? 0 }
    var indirect: Bool { words > 4 }
    var needsWrapper: Bool { optional != 0 || managed != nil }
    var words: Int { fields.count + (optional | strings).nonzeroBitCount }
    func isString(_ i: Int) -> Bool { strings & (1 << i) != 0 }
    func isBool(_ i: Int) -> Bool { booleans & (1 << i) != 0 }
    // Four nibbles shared with FTLSRuntime.RecordShape.
    var shape: Int { fields.count | (Int(booleans) << 4) | (Int(optional) << 8) | (Int(strings) << 12) }
    func isOptional(_ i: Int) -> Bool { optional & (1 << i) != 0 }
    func isMutable(_ i: Int) -> Bool { mutable & (1 << i) != 0 }
    func spelling(_ i: Int) -> String {
        if isString(i) { return "String" }
        if isBool(i) { return "Bool" }
        return isOptional(i) ? "Int?" : "Int"
    }
    func slot(_ i: Int) -> Int { i + (Int(optional | strings) & ((1 << i) - 1)).nonzeroBitCount }
    var size: Int {
        let last = fields.count - 1
        return words * 8 - (isOptional(last) || isBool(last) ? 7 : 0)
    }

    func valid(module: String) -> Bool {
        guard isIdentifier(name), name != "_", (1...4).contains(fields.count),
              Int(mutable | optional | strings | booleans) < (1 << fields.count), !hashable || equatable,
              fields.allSatisfy({ isIdentifier($0) && $0 != "_" }),
              Set(fields).count == fields.count,
              parameters.allSatisfy(fields.indices.contains), Set(parameters).count == parameters.count,
              coding.count == fields.count, Set(coding.map(\.index)) == Set(fields.indices),
              Set(coding.compactMap(\.key)).count == coding.compactMap(\.key).count else { return false }
        if let managed {
            // Adjacent byte fields require packed offsets. Reject that layout
            // until the register slots and memory offsets are independent.
            guard strings != 0, optional == 0, strings & booleans == 0,
                  booleans & (booleans >> 1) == 0,
                  managed.defaults & ~(strings | booleans) == 0,
                  managed.trueDefaults & ~(managed.defaults & booleans) == 0,
                  fields.indices.allSatisfy({ managed.defaults & (1 << $0) == 0 || parameters.contains($0) }),
                  coding.allSatisfy({ (!isString($0.index) && !isBool($0.index)) || ($0.key != nil && !$0.decodeDefault) })
            else { return false }
        } else if words > 4 { return false }
        return SwiftSymbol.recordInitializer(module: module, type: self) != nil
    }

    private static func number(_ id: NodeID, tree: FileTree) -> Int? {
        if tree[id].kind == .integer { return Int(tree.text(id)) }
        if tree[id].kind == .prefix, tree.text(id) == "-", let child = tree.children(id).first,
           tree[child].kind == .integer { return Int("-" + tree.text(child)) }
        return nil
    }

    static func candidate(_ record: Record, in tree: FileTree, module: String) -> Self? {
        let name = record.name
        guard tree.publicNominals.contains(name), (1...4).contains(record.fields.count),
              let inheritance = tree.inheritances.first(where: { tree.text($0) == name }),
              !tree.records.contains(where: { $0.name.hasPrefix(name + ".") }) else { return nil }
        let bases = tree.children(inheritance).map(tree.text)
        guard bases.contains("Codable"),
              bases.allSatisfy({ ["Codable", "Sendable", "Hashable", "Equatable"].contains($0) }) else {
            return nil
        }
        let fields = record.fields.map(tree.text)
        var keys: [Int: String] = [:]
        var order: [Int] = []
        let nested = tree.enumerations.filter { tree.text($0).hasPrefix(name + ".") }
        if let id = nested.first {
            let type = name + ".CodingKeys"
            guard nested.count == 1, tree.text(id) == type,
                  let decl = tree.inheritances.first(where: { tree.text($0) == type }),
                  tree.children(decl).map(tree.text) == ["String", "CodingKey"],
                  let raw = tree.stringRawValues[id], !tree.functions.contains(where: { $0.owner == type }) else {
                return nil
            }
            for (key, wire) in zip(tree.children(id), raw) {
                guard let i = fields.firstIndex(of: tree.text(key)), keys[i] == nil else { return nil }
                keys[i] = wire
                order.append(i)
            }
            order += fields.indices.filter { keys[$0] == nil }
        } else {
            order = Array(fields.indices)
            for i in order { keys[i] = fields[i] }
        }
        var mutable: UInt8 = 0, optional: UInt8 = 0
        var strings: UInt8 = 0, booleans: UInt8 = 0
        var coding: [Coding] = []
        for i in order {
            let field = record.fields[i]
            let parts = tree.children(field)
            guard tree.publicFields.contains(field), (1...2).contains(parts.count),
                  tree.restrictions[Int(tree[field].offset)] == nil else { return nil }
            let spelling = tree.text(parts.first!)
            let nullable = spelling == "Int?"
            let variable = tree[field].kind == .variable
            switch spelling {
            case "Int", "Int?": break
            case "String" where parts.count == 1: strings |= 1 << i
            case "Bool" where parts.count == 1: booleans |= 1 << i
            default: return nil
            }
            if variable { mutable |= 1 << i }
            if nullable { optional |= 1 << i }
            let initial = parts.dropFirst().first
            let value = initial.flatMap { number($0, tree: tree) }
            if let initial, value == nil {
                guard nullable, tree[initial].kind == .reference, tree.text(initial) == "nil" else { return nil }
            }
            // A missing CodingKey needs a usable initial value. An immutable
            // property with a default is encoded but never read from input.
            if keys[i] == nil, initial == nil, !(nullable && variable) { return nil }
            let preserve = keys[i] == nil || (!variable && initial != nil)
            coding.append(Coding(index: i, key: keys[i], decodeDefault: preserve, value: preserve ? value : nil))
        }
        let initializers = tree.functions.filter { $0.owner == name && $0.kind == .initializer }
        guard initializers.count == 1, let initializer = initializers.first else { return nil }
        var parameters: [Int] = []
        var defaults: UInt8 = 0, trueDefaults: UInt8 = 0
        for param in initializer.parameters {
            let parts = tree.children(param)
            guard (2...3).contains(parts.count), let label = parts.dropFirst().first,
                  let i = fields.firstIndex(of: tree.text(label)),
                  let declared = tree.children(record.fields[i]).first,
                  tree.text(parts.first!) == tree.text(declared) else { return nil }
            if parts.count == 3, let node = parts.last {
                switch tree[node].kind {
                case .string where strings & (1 << i) != 0 && tree.text(node) == "\"\"": break
                case .boolean where booleans & (1 << i) != 0:
                    if tree.text(node) == "true" { trueDefaults |= 1 << i }
                default: return nil
                }
                defaults |= 1 << i
            }
            parameters.append(i)
        }
        guard strings != 0 || booleans == 0 else { return nil }
        let managed = strings == 0 ? nil : Managed(strings: strings, booleans: booleans, defaults: defaults,
                                                    trueDefaults: trueDefaults)
        let type = Self(name: name, fields: fields, mutable: mutable, optional: optional,
                        parameters: parameters, managed: managed,
                        coding: coding, sendable: bases.contains("Sendable"),
                        hashable: bases.contains("Hashable"), equatable: record.equatable)
        return type.valid(module: module) ? type : nil
    }

    var declarations: String {
        var source = "@frozen public struct " + quoted(name) + " : Swift.Codable"
        if hashable { source += ", Swift.Hashable" }
        else if equatable { source += ", Swift.Equatable" }
        if sendable { source += ", Swift.Sendable" }
        source += " {\n"
        for (i, field) in fields.enumerated() {
            let keyword = isMutable(i) ? "var" : "let"
            source += "  public \(keyword) \(quoted(field)): Swift.\(spelling(i))\n"
        }
        let labels = parameters.map { i in
            let parameter = quoted(fields[i]) + ": Swift." + spelling(i)
            guard let managed, managed.defaults & (1 << i) != 0 else { return parameter }
            if isString(i) { return parameter + " = \"\"" }
            return parameter + (managed.trueDefaults & (1 << i) != 0 ? " = true" : " = false")
        }.joined(separator: ", ")
        source += "  public init(\(labels))\n"
        source += "  public init(from decoder: any Swift.Decoder) throws\n"
        source += "  public func encode(to encoder: any Swift.Encoder) throws\n"
        if equatable {
            source += "  public static func == (a: \(quoted(name)), b: \(quoted(name))) -> Swift.Bool\n"
        }
        if hashable {
            source += "  public var hashValue: Swift.Int { get }\n"
            source += "  public func hash(into hasher: inout Swift.Hasher)\n"
        }
        return source + "}\n"
    }

    private func quoted(_ name: String) -> String { "`\(name)`" }
}
