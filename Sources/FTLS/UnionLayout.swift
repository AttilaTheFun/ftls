import FTLSCore

// ARM64 Linux enums whose largest payload is a String. Swift groups
// empty cases after all payloads. Multi-payload layouts use a separate
// tag at byte 16. Single-String errors use String's extra inhabitants.
struct UnionLayout: Codable, Equatable, Sendable {
    enum Kind: Int, Codable, Sendable {
        case empty, flag, integer, real, text, list, map, optionalText, nested, stringArray

        func spelling(_ name: String) -> String {
            switch self {
            case .empty, .nested: return ""
            case .flag: return "Swift.Bool"
            case .integer: return "Swift.Int"
            case .real: return "Swift.Double"
            case .optionalText: return "Swift.String?"
            case .text: return "Swift.String"
            case .stringArray: return "[Swift.String]"
            case .list: return "[`\(name)`]"
            case .map: return "[Swift.String: `\(name)`]"
            }
        }

        var mangling: String {
            switch self {
            case .empty, .nested: return ""
            case .flag: return "Sb"
            case .integer: return "Si"
            case .real: return "Sd"
            case .optionalText: return "SSSg"
            case .text: return "SS"
            case .stringArray: return "SaySSG"
            case .list: return "SayACG"
            case .map: return "SDySSACG"
            }
        }
    }

    let name: String
    let cases: [String]
    let kinds: [Kind]
    let labels: [String?]?
    let sendable: Bool
    let stringError: Bool?
    var nestedType: String?
    var entries: [UnionEntry]?

    init?(name: String, cases: [String], fields: [Field?], labels: [String?]? = nil, sendable: Bool,
          stringError: Bool = false) {
        self.name = name
        self.cases = cases
        self.labels = labels
        self.sendable = sendable
        self.stringError = stringError ? true : nil
        var result: [Kind] = []
        for field in fields {
            guard let field else { result.append(.empty); continue }
            switch field.type {
            case .record(let other) where name.contains("."):
                nestedType = other
                result.append(.nested)
            case .bool: result.append(.flag)
            case .scalar(.nativeInt): result.append(.integer)
            case .scalar(.f64): result.append(.real)
            case .optional(.string): result.append(.optionalText)
            case .string: result.append(.text)
            case .array(.string) where stringError: result.append(.stringArray)
            case .collection(let owner, let keyed) where owner == name: result.append(keyed ? .map : .list)
            default: return nil
            }
        }
        kinds = result
        guard valid else { return nil }
    }

    var optionalTexts: Bool { kinds.allSatisfy { $0 == .optionalText } }
    var stringArrayError: Bool { stringError == true && kinds.contains(.stringArray) }

    var valid: Bool {
        if let labels {
            guard nestedType == nil, labels.count == kinds.count, labels.contains(where: { $0 != nil }) else { return false }
            for (label, kind) in zip(labels, kinds) {
                if let label, kind == .empty || label == "_" || !isIdentifier(label) { return false }
            }
        }
        if let stringError {
            guard stringError, nestedType == nil, entries == nil, labels == nil else { return false }
        }
        if let nestedType {
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { isIdentifier(String($0)) } && isIdentifier(nestedType) &&
                cases.count == 3 && Set(cases).count == 3 && cases.allSatisfy(isIdentifier) && kinds == [.integer, .empty, .nested]
        }
        guard !kinds.contains(.nested), isIdentifier(name), name != "_",
              kinds.count == cases.count, cases.allSatisfy({ isIdentifier($0) && $0 != "_" }),
              Set(cases).count == cases.count else { return false }
        if stringError == true {
            let payloads = kinds.filter { $0 != .empty }
            return (2...16).contains(cases.count) &&
                (payloads == [.text] || payloads == [.text, .stringArray] || payloads == [.stringArray, .text])
        }
        guard !kinds.contains(.stringArray) else { return false }
        if twoPayloads { return true }
        guard (3...16).contains(cases.count) else { return false }
        return optionalTexts || (!kinds.contains(.optionalText) && kinds.contains(.empty) &&
            kinds.contains(.text) && (kinds.contains(.real) || kinds.contains(.integer)))
    }

    var twoPayloads: Bool { kinds == [.integer, .text] || kinds == [.text, .integer] }

    var order: [Int] {
        kinds.indices.filter { kinds[$0] != .empty } + kinds.indices.filter { kinds[$0] == .empty }
    }

    var payloadCount: Int { kinds.filter { $0 != .empty }.count }
    var sharedEmptyTag: Int? { cases.count > payloadCount + 1 ? payloadCount : nil }

    // Swift gives each case a unique metadata ordinal. All empty cases
    // share one physical tag and store a zero-based index at byte zero.
    func representation(_ ordinal: Int) -> (tag: Int, index: Int?) {
        if let tag = sharedEmptyTag, ordinal >= tag { return (tag, ordinal - tag) }
        return (ordinal, nil)
    }

    // One nibble per physical tag. Only the first fifteen can carry payloads.
    var shape: Int {
        // Empty indices fit in the low word. The Int operations compare
        // that word and never retain or release either payload word.
        let shared = sharedEmptyTag
        return order.enumerated().reduce(0) { bits, entry in
            let kind: Kind = entry.offset == shared ? .integer : kinds[entry.element]
            // The payload helpers receive String metadata for [String].
            let code: Kind = kind == .stringArray ? .list : kind
            return bits | (code.rawValue << (entry.offset * 4))
        }
    }

    var declarations: String {
        if let nestedType {
            let parts = name.split(separator: ".")
            let short = String(parts[1])
            var body = "extension \(parts[0]) {\n  @frozen public enum \(short): Swift.Equatable"
            if sendable { body += ", Swift.Sendable" }
            body += " {\n    case \(cases[0])(Swift.Int)\n    case \(cases[1])\n    case \(cases[2])(\(nestedType))\n"
            body += "    public static func == (lhs: \(short), rhs: \(short)) -> Swift.Bool\n"
            for entry in entries ?? [] { body += entry.declaration(owner: name) }
            return body + "  }\n}\n"
        }
        var s = "@frozen public enum `\(name)` : Swift.Equatable"
        if stringError == true { s += ", Swift.Error" }
        if sendable { s += ", Swift.Sendable" }
        s += " {\n"
        for i in cases.indices {
            let item = cases[i], kind = kinds[i]
            s += "  case `\(item)`"
            if kind != .empty {
                let label = labels?[i].map { "`\($0)`: " } ?? ""
                s += "(\(label)\(kind.spelling(name)))"
            }
            s += "\n"
        }
        // Stock Swift gives synthesized payload equality a distinct symbol.
        // An explicit operator declaration would import a user-defined ==.
        s += "  @_implements(Swift.Equatable, ==(_:_:))\n"
        s += "  public static func __derived_enum_equals(_ a: `\(name)`, _ b: `\(name)`) -> Swift.Bool\n"
        for entry in entries ?? [] where entry.form != .parse { s += entry.declaration(owner: name) }
        s += "}\n"
        for entry in entries ?? [] where entry.form == .parse { s += entry.declaration(owner: name) }
        return s
    }
}
