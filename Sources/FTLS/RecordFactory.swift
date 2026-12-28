import FTLSCore

extension WordRecord {
    /// A static function with a managed record result. The entry point
    /// borrows its parameters, including indirect values, until the call
    /// returns the owned lanes of the new record.
    struct FactoryParameter: Codable, Equatable, Sendable {
        enum Kind: Codable, Equatable, Sendable {
            case text, flag, strings, dictionary
            case array(String), tag(String), record(String)
        }
        enum Default: String, Codable, Sendable {
            case absent = "nil", empty = "\"\"", list = "[]"
        }
        let label: String
        let kind: Kind
        let nullable: Bool
        let fallback: Default?

        // The supported nested payload enums occupy two words and a tag.
        // Top-level raw enums occupy a single argument register.
        var packedTag: Bool {
            if case .tag(let type) = kind { return type.contains(".") }
            return false
        }

        init?(field: Int, in record: WordRecord) {
            label = record.fields[field]
            nullable = true
            fallback = nil
            if record.isNullableString(field) { kind = .text }
            else if record.isOptionalBool(field) { kind = .flag }
            else if let tag = record.tagField(field), tag.payload != nil { kind = .tag(record.name + "." + tag.name) }
            else { return nil }
        }

        init?(_ parameter: Parameter, in tree: FileTree, records: [String: WordRecord]) {
            label = parameter.label
            nullable = parameter.type != parameter.type.payload
            switch parameter.type.payload {
            case .string: kind = .text
            case .bool: kind = .flag
            case .array(.string): kind = .strings
            case .collection("String", true): kind = .dictionary
            case .collection(let type, false) where records[type] != nil: kind = .array(type)
            case .record(let type) where records[type] != nil: kind = .record(type)
            case .record(let type) where !nullable || type.contains("."): kind = .tag(type)
            default: return nil
            }
            if let value = parameter.defaultValue {
                switch tree[value].kind {
                case .reference where tree.text(value) == "nil" && nullable: fallback = .absent
                case .array where tree.children(value).isEmpty && kind == .strings && !nullable: fallback = .list
                case .string where tree.text(value) == "\"\"" && kind == .text && !nullable: fallback = .empty
                default: return nil
                }
            } else { fallback = nil }
        }

        func valid(records: [WordRecord], enums: [ModuleInterface.RawEnum]) -> Bool {
            guard label == "_" || isIdentifier(label) else { return false }
            switch fallback {
            case .absent where !nullable, .list where nullable || kind != .strings,
                 .empty where nullable || kind != .text: return false
            default: break
            }
            switch kind {
            case .tag(let name):
                if !packedTag { return !nullable && enums.contains { $0.name == name } }
                return records.contains { record in
                    record.tags.contains { $0.payload != nil && name == record.name + "." + $0.name }
                }
            case .array(let name): return records.contains { $0.name == name && $0.parentName == nil }
            case .record(let name):
                guard let item = records.first(where: { $0.name == name }), item.parentName == nil else { return false }
                if item.directTagList { return !nullable }
                return item.indirect && item.managed != nil && item.tags.allSatisfy { $0.nullable != true } &&
                    (!nullable || item.isString(0) && !item.isNullableString(0))
            case .flag: return true
            default: return true
            }
        }

        var spelling: String {
            let value: String = switch kind {
            case .text: "String"
            case .flag: "Bool"
            case .strings: "[String]"
            case .dictionary: "[String:String]"
            case .tag(let type), .record(let type): type
            case .array(let type): "[" + type + "]"
            }
            return value + (nullable ? "?" : "")
        }
    }
}
