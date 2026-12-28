import FTLSCore

// ARM64 Linux multi-payload enums whose largest payload is a String.
// A full-width numeric payload leaves no shared spare bits. The tag is
// the byte at offset 16. Swift groups the empty case after all payloads.
struct UnionLayout: Codable, Equatable, Sendable {
    enum Kind: Int, Codable, Sendable {
        case empty, flag, integer, real, text, list, map, optionalText

        func spelling(_ name: String) -> String {
            switch self {
            case .empty: return ""
            case .flag: return "Swift.Bool"
            case .integer: return "Swift.Int"
            case .real: return "Swift.Double"
            case .optionalText: return "Swift.String?"
            case .text: return "Swift.String"
            case .list: return "[`\(name)`]"
            case .map: return "[Swift.String: `\(name)`]"
            }
        }

        var mangling: String {
            switch self {
            case .empty: return ""
            case .flag: return "Sb"
            case .integer: return "Si"
            case .real: return "Sd"
            case .optionalText: return "SSSg"
            case .text: return "SS"
            case .list: return "SayACG"
            case .map: return "SDySSACG"
            }
        }
    }

    let name: String
    let cases: [String]
    let kinds: [Kind]
    let sendable: Bool
    var entries: [UnionEntry]?

    init?(name: String, cases: [String], fields: [Field?], sendable: Bool) {
        self.name = name
        self.cases = cases
        self.sendable = sendable
        var result: [Kind] = []
        for field in fields {
            guard let field else { result.append(.empty); continue }
            switch field.type {
            case .bool: result.append(.flag)
            case .scalar(.nativeInt): result.append(.integer)
            case .scalar(.f64): result.append(.real)
            case .optional(.string): result.append(.optionalText)
            case .string: result.append(.text)
            case .collection(let owner, let keyed) where owner == name: result.append(keyed ? .map : .list)
            default: return nil
            }
        }
        kinds = result
        guard valid else { return nil }
    }

    var optionalTexts: Bool { kinds.allSatisfy { $0 == .optionalText } }

    var valid: Bool {
        isIdentifier(name) && name != "_" && (3...16).contains(cases.count) &&
        kinds.count == cases.count && cases.allSatisfy { isIdentifier($0) && $0 != "_" } &&
        Set(cases).count == cases.count && (optionalTexts || (!kinds.contains(.optionalText) && kinds.filter { $0 == .empty }.count == 1 &&
        kinds.contains(.text) && (kinds.contains(.real) || kinds.contains(.integer))))
    }

    var order: [Int] {
        kinds.indices.filter { kinds[$0] != .empty } + kinds.indices.filter { kinds[$0] == .empty }
    }

    // One nibble per ABI tag. Only the first fifteen can carry payloads.
    var shape: Int {
        order.enumerated().reduce(0) { $0 | (kinds[$1.element].rawValue << ($1.offset * 4)) }
    }

    var declarations: String {
        var s = "@frozen public enum `\(name)` : Swift.Equatable"
        if sendable { s += ", Swift.Sendable" }
        s += " {\n"
        for (item, kind) in zip(cases, kinds) {
            s += "  case `\(item)`"
            if kind != .empty { s += "(\(kind.spelling(name)))" }
            s += "\n"
        }
        s += "  public static func == (lhs: `\(name)`, rhs: `\(name)`) -> Swift.Bool\n"
        for entry in entries ?? [] where entry.form != .parse { s += entry.declaration(owner: name) }
        s += "}\n"
        for entry in entries ?? [] where entry.form == .parse { s += entry.declaration(owner: name) }
        return s
    }
}
