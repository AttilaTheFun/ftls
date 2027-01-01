import FTLSCore

/// The public, validated module interface is the authority for field offsets.
/// No foreign type is re-declared or given a second metadata accessor here.
final class ImportedPredicate: Sendable {
    let symbol: String
    let layout: WordRecord

    init?(_ record: WordRecord, _ name: String, origin: String, module: String) {
        guard record.indirect, record.size <= 4096, record.parentName == nil,
              !record.fields.contains(name), !["id", "hashValue", "description"].contains(name),
              record.members?.contains(where: { $0.name == name }) != true,
              record.projections?.contains(where: { $0.name == name }) != true,
              record.flagGetters?.contains(name) != true, record.presenceFlag?.name != name,
              let symbol = SwiftSymbol.importedBoolGetter(origin: origin, owner: record.name,
                                                          module: module, name: name) else { return nil }
        self.symbol = symbol
        layout = record
    }

    func lower(_ tree: FileTree, function: Function, imports: Int) throws -> Body {
        var body = Body(locals: [.nativeUInt])
        func fail(_ node: NodeID, _ message: String) -> CompilerDiagnostic {
            tree.file.error(Int(tree[node].offset), message)
        }
        func expression(_ block: NodeID, exit: Bool) throws -> NodeID {
            var node = block
            if tree[node].kind == .block {
                let lines = tree.children(node)
                guard lines.count == 1, let first = lines.first else {
                    throw fail(block, "expected one predicate expression")
                }
                node = first
            }
            if exit, tree[node].kind == .exit, let result = tree.children(node).first { node = result }
            return node
        }
        func field(_ id: NodeID) throws -> Int {
            let parts = tree.children(id)
            let explicit = tree[id].kind == .member && parts.count == 1 && parts.first.map {
                tree[$0].kind == .reference && tree.text($0) == "self"
            } == true
            guard explicit || tree[id].kind == .reference, let i = layout.fields.firstIndex(of: tree.text(id)) else {
                throw fail(id, "expected a public stored field of '\(layout.name)'")
            }
            return i
        }
        func load(_ type: Scalar, _ offset: Int, at id: NodeID) throws {
            let width = type == .u8 || type == .bool ? 1 : 8
            guard offset >= 0, offset % width == 0, offset + width <= layout.size else {
                throw fail(id, "invalid borrowed field displacement")
            }
            body.code += [.get(0), .borrowedLoad(type, offset: offset)]
        }
        func emit(_ id: NodeID, depth: Int = 0) throws {
            guard depth < 48, body.code.count < 4096 else { throw fail(id, "predicate exceeds expression limits") }
            let name = tree.text(id)
            let parts = tree.children(id)
            switch tree[id].kind {
            case .boolean:
                body.code.append(.literal(.bool, name == "true" ? 1 : 0))
            case .prefix where name == "!":
                try emit(parts.first!, depth: depth + 1)
                body.code.append(.not)
            case .binary where name == "&&" || name == "||":
                try emit(parts.first!, depth: depth + 1)
                body.code.append(.booleanBranch)
                if name == "&&" { try emit(parts.last!, depth: depth + 1) }
                else { body.code.append(.literal(.bool, 1)) }
                body.code.append(.alternate)
                if name == "||" { try emit(parts.last!, depth: depth + 1) }
                else { body.code.append(.literal(.bool, 0)) }
                body.code.append(.end)
            case .member where name == "isEmpty" && parts.count == 1 && tree.text(parts.first!) != "self":
                let i = try field(parts.first!)
                let offset = layout.offset(i)
                if layout.isString(i), !layout.isNullableString(i), layout.wrapper?.index != i, layout.group(i) == nil {
                    try load(.u64, offset, at: id)
                    try load(.u64, offset + 8, at: id)
                    body.code.append(.call(imports + StringOperation.allCases.firstIndex(of: .isEmpty)!))
                } else if let list = layout.arrayField(i), list.nullable != true, list.dictionary != true,
                          list.enumeration != true, let element = ArrayElement(rawValue: "[\(list.element)]"),
                          let slot = ArrayOperation.slots[element]?[.count] {
                    try load(.nativeUInt, offset, at: id)
                    body.code += [.call(imports + slot), .literal(.nativeInt, 0), .binary(.eq, .nativeInt)]
                } else { throw fail(id, "expected a nonoptional String or supported Array field") }
            case .reference, .member:
                let i = try field(id)
                guard layout.isBool(i), !layout.isOptionalBool(i) else {
                    throw fail(id, "expected a nonoptional Bool field")
                }
                try load(.bool, layout.offset(i), at: id)
            default:
                throw fail(id, "unsupported imported record predicate")
            }
        }

        let root = try expression(function.body, exit: true)
        if tree[root].kind == .selection {
            let parts = tree.children(root)
            guard let subject = parts.first else { throw fail(root, "expected a switch subject") }
            let i = try field(subject)
            guard let tag = layout.tagField(i), tag.importable, tag.nullable != true,
                  (2...64).contains(tag.cases.count) else {
                throw fail(subject, "expected a nonoptional nested enum field with 2...64 cases")
            }
            var seen = Set<Int>()
            for arm in parts.dropFirst() {
                let items = tree.children(arm)
                guard tree[arm].kind == .arm, items.count >= 2, let result = items.last else {
                    throw fail(arm, "expected explicit cases in a predicate switch")
                }
                let value = try expression(result, exit: false)
                for pattern in items.dropLast() {
                    guard tree[pattern].kind == .member, tree.children(pattern).isEmpty,
                          let which = tag.cases.firstIndex(of: tree.text(pattern)), seen.insert(which).inserted else {
                        throw fail(pattern, "expected one distinct case of '\(tag.name)'")
                    }
                    if seen.count < tag.cases.count {
                        try load(.u8, layout.offset(i), at: subject)
                        body.code += [.literal(.u8, UInt64(which)), .binary(.eq, .u8), .booleanBranch]
                    }
                    try emit(value)
                    if seen.count < tag.cases.count { body.code.append(.alternate) }
                }
            }
            guard seen.count == tag.cases.count else { throw fail(root, "non-exhaustive switch over '\(tag.name)'") }
            body.code += Array(repeating: .end, count: seen.count - 1)
        } else { try emit(root) }
        body.code.append(.exit)
        return body
    }
}
