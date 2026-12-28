import FTLSCore

/// A frozen record with one to four Int fields is returned directly in
/// x0...x3. Each member owns one complete machine word, including in
/// generic storage. Reject any other representation before exporting it.
struct WordRecord: Codable, Equatable, Sendable {
    let name: String
    let fields: [String]
    let mutable: UInt8
    let sendable: Bool
    let hashable: Bool
    let equatable: Bool

    func valid(module: String) -> Bool {
        guard isIdentifier(name), name != "_", (1...4).contains(fields.count),
              Int(mutable) < (1 << fields.count), !hashable || equatable,
              fields.allSatisfy({ isIdentifier($0) && $0 != "_" }),
              Set(fields).count == fields.count else { return false }
        return SwiftSymbol.recordInitializer(module: module, type: self) != nil
    }

    static func candidate(_ record: Record, in tree: FileTree, module: String) -> Self? {
        let name = record.name
        guard tree.publicNominals.contains(name), (1...4).contains(record.fields.count),
              let inheritance = tree.inheritances.first(where: { tree.text($0) == name }),
              !tree.enumerations.contains(where: { tree.text($0).hasPrefix(name + ".") }),
              !tree.records.contains(where: { $0.name.hasPrefix(name + ".") }) else { return nil }
        let bases = tree.children(inheritance).map(tree.text)
        guard bases.contains("Codable"),
              bases.allSatisfy({ ["Codable", "Sendable", "Hashable", "Equatable"].contains($0) }) else {
            return nil
        }
        var mutable: UInt8 = 0
        for (i, field) in record.fields.enumerated() {
            let parts = tree.children(field)
            guard tree.publicFields.contains(field), parts.count == 1,
                  tree.text(parts.first!) == "Int", tree.restrictions[Int(tree[field].offset)] == nil else {
                return nil
            }
            if tree[field].kind == .variable { mutable |= 1 << i }
        }
        let type = Self(name: name, fields: record.fields.map(tree.text), mutable: mutable,
                        sendable: bases.contains("Sendable"), hashable: bases.contains("Hashable"),
                        equatable: record.equatable)
        return type.valid(module: module) ? type : nil
    }

    var declarations: String {
        var source = "@frozen public struct " + quoted(name) + " : Swift.Codable"
        if hashable { source += ", Swift.Hashable" }
        else if equatable { source += ", Swift.Equatable" }
        if sendable { source += ", Swift.Sendable" }
        source += " {\n"
        for (i, field) in fields.enumerated() {
            let keyword = mutable & (1 << i) == 0 ? "let" : "var"
            source += "  public \(keyword) \(quoted(field)): Swift.Int\n"
        }
        let labels = fields.map { quoted($0) + ": Swift.Int" }.joined(separator: ", ")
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
