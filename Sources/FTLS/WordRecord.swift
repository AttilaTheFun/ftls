import FTLSCore

/// A frozen record of Int and Int? fields occupying at most four Swift
/// argument registers. An optional has an eight-byte payload and one tag
/// byte. Only the following field requires the alignment padding.
struct WordRecord: Codable, Equatable, Sendable {
    let name: String
    let fields: [String]
    let mutable: UInt8
    let optional: UInt8
    let parameters: [Int]
    let coding: [Coding]
    let sendable: Bool
    let hashable: Bool
    let equatable: Bool

    struct Coding: Codable, Equatable, Sendable {
        let index: Int
        let key: String?
        let decodeDefault: Bool
        let value: Int?
    }

    var words: Int { fields.count + optional.nonzeroBitCount }
    func isOptional(_ i: Int) -> Bool { optional & (1 << i) != 0 }
    func isMutable(_ i: Int) -> Bool { mutable & (1 << i) != 0 }
    func spelling(_ i: Int) -> String { isOptional(i) ? "Int?" : "Int" }
    func slot(_ i: Int) -> Int { i + (Int(optional) & ((1 << i) - 1)).nonzeroBitCount }
    var size: Int { words * 8 - (isOptional(fields.count - 1) ? 7 : 0) }

    func valid(module: String) -> Bool {
        guard isIdentifier(name), name != "_", (1...4).contains(words), !fields.isEmpty,
              Int(mutable | optional) < (1 << fields.count), !hashable || equatable,
              fields.allSatisfy({ isIdentifier($0) && $0 != "_" }),
              Set(fields).count == fields.count,
              parameters.allSatisfy(fields.indices.contains), Set(parameters).count == parameters.count,
              coding.count == fields.count, Set(coding.map(\.index)) == Set(fields.indices),
              Set(coding.compactMap(\.key)).count == coding.compactMap(\.key).count else { return false }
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
        var coding: [Coding] = []
        for i in order {
            let field = record.fields[i]
            let parts = tree.children(field)
            guard tree.publicFields.contains(field), (1...2).contains(parts.count),
                  tree.restrictions[Int(tree[field].offset)] == nil else { return nil }
            let spelling = tree.text(parts.first!)
            let nullable = spelling == "Int?"
            let variable = tree[field].kind == .variable
            guard nullable || spelling == "Int" else { return nil }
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
        for param in initializer.parameters {
            let parts = tree.children(param)
            guard parts.count == 2, let label = parts.last, let i = fields.firstIndex(of: tree.text(label)),
                  tree.text(parts.first!) == (optional & (1 << i) == 0 ? "Int" : "Int?") else { return nil }
            parameters.append(i)
        }
        let type = Self(name: name, fields: fields, mutable: mutable, optional: optional,
                        parameters: parameters, coding: coding, sendable: bases.contains("Sendable"),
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
        let labels = parameters.map { quoted(fields[$0]) + ": Swift." + spelling($0) }.joined(separator: ", ")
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
