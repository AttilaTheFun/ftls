import FTLSCore

// Private collection helpers use Swift's one-word reference conventions.
// At a collection boundary, store only the active payload. Locals continue
// to use the ordinary flat tag and lanes used by switch and if case.
enum CellOperation: String, CaseIterable {
    case tag, release, empty
    case putFlag, putInteger, putReal, putText, putList, putMap
    case getFlag, getInteger, getReal, getText, getList, getMap
    case makeList, copyList, dropList, countList, equalList
    case makeMap, copyMap, dropMap, countMap, equalMap
    case at, find, append, insert, keys

    var signature: Signature {
        let ref = Scalar.nativeUInt
        switch self {
        case .tag: return Signature(parameters: [ref], result: .i32)
        case .release, .dropList, .dropMap: return Signature(parameters: [ref], result: .void)
        case .empty: return Signature(parameters: [.i32], result: ref)
        case .putFlag: return Signature(parameters: [.i32, .bool], result: ref)
        case .putInteger: return Signature(parameters: [.i32, .nativeInt], result: ref)
        case .putReal: return Signature(parameters: [.i32, .f64], result: ref)
        case .putText: return Signature(parameters: [.i32, .u64, .u64], result: ref)
        case .putList, .putMap: return Signature(parameters: [.i32, ref], result: ref)
        case .getFlag: return Signature(parameters: [ref], result: .bool)
        case .getInteger, .countList, .countMap: return Signature(parameters: [ref], result: .nativeInt)
        case .getReal: return Signature(parameters: [ref], result: .f64)
        case .getText: return Signature(parameters: [ref], result: .u64, moreResults: [.u64], swiftString: true)
        case .getList, .getMap, .copyList, .copyMap, .keys: return Signature(parameters: [ref], result: ref)
        case .makeList, .makeMap: return Signature(parameters: [], result: ref)
        case .equalList, .equalMap: return Signature(parameters: [ref, ref], result: .bool)
        case .at: return Signature(parameters: [ref, .nativeInt], result: ref)
        case .find: return Signature(parameters: [ref, .u64, .u64], result: ref)
        case .append: return Signature(parameters: [ref, ref], result: ref)
        case .insert: return Signature(parameters: [ref, .u64, .u64, ref, .bool], result: ref)
        }
    }

    var slot: Int {
        StringOperation.allCases.count + ArrayOperation.entries.count + Self.allCases.firstIndex(of: self)!
    }
}

extension ImportedFunction {
    init(cell: CellOperation) {
        module = "<runtime>"
        name = "ftls1_cell_" + cell.rawValue
        symbol = name
        labels = []
        stringParameters = []
        signature = cell.signature
    }
}

extension ValueChecker {
    func cellCall(_ op: CellOperation, _ inputs: Value...) {
        for value in inputs { push(value) }
        if let base = inputs.first, case .collection(let item, _) = base.type {
            collectionCall(op, item: item)
        } else { body.code.append(.call(index.functions.count + op.slot)) }
    }

    private func transferCell(_ type: ValueType, storing: Bool, at id: NodeID) throws -> CellOperation {
        switch type {
        case .bool: return storing ? .putFlag : .getFlag
        case .scalar(.nativeInt): return storing ? .putInteger : .getInteger
        case .scalar(.f64): return storing ? .putReal : .getReal
        case .string: return storing ? .putText : .getText
        case .collection(_, let keyed):
            return keyed ? (storing ? .putMap : .getMap) : (storing ? .putList : .getList)
        default: throw error(id, "unsupported collection element payload")
        }
    }

    private func packCell(_ item: Value, at id: NodeID) throws -> Value {
        let result = allocate(.scalar(.nativeUInt))
        let tag = Value(type: .scalar(.i32), first: item.first, count: 1)
        let groups = index.layouts[item.type]!.payloadGroups
        for (field, tags) in groups {
            testTags(tags, of: item)
            body.code.append(.branch)
            cellCall(try transferCell(field.type, storing: true, at: id), tag, project(item, field))
            pop(result)
            body.code.append(.alternate)
        }
        cellCall(.empty, tag)
        pop(result)
        for _ in groups { body.code.append(.end) }
        return result
    }

    private func recordArguments(_ name: String, accessor: Int) {
        let record = index.wordRecords[name]!
        let spare = record.tags.first(where: { $0.nullable == true }).flatMap { child in
            child.nullable == true ? (child.index + 1) << 16 | child.cases.count : nil
        } ?? 0
        if let shape = index.shapeAccessors[name] {
            body.code.append(.call(index.functions.count + shape))
        } else {
            body.code.append(.literal(.nativeUInt, UInt64(record.shape)))
        }
        body.code += [.literal(.nativeUInt, UInt64(spare)),
                      .literal(.nativeUInt, 0), .call(index.functions.count + accessor)]
    }

    func readCell(_ base: Value, item: String, keyed: Bool, key: Value, at id: NodeID) throws -> Value {
        if keyed, item.first == "[", let slot = index.arrayMapAccess {
            let element = String(item.dropFirst().dropLast())
            guard let accessor = index.listAccessors[element] else { throw error(id, "missing array metadata") }
            push(base)
            push(key)
            let result = allocate(.optional(.collection(element, keyed: false)))
            body.code += [.literal(.nativeUInt, 0), .call(index.functions.count + accessor),
                          .call(index.functions.count + slot + 1), .set(result.first + 1),
                          .get(result.first + 1), .literal(.nativeUInt, 0), .binary(.ne, .nativeUInt), .set(result.first)]
            return try acceptOwned(result, at: id)
        }
        if item == "String", keyed, let slot = index.stringMapAccess {
            push(base)
            push(key)
            body.code.append(.call(index.functions.count + slot + 1))
            let result = allocate(.optional(.string))
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if let accessor = index.enumAccessors[item] {
            push(base)
            push(key)
            body.code += [.literal(.nativeUInt, 0), .call(index.functions.count + accessor),
                          .call(index.functions.count + index.enumRead)]
            let result = allocate(.record(item))
            pop(result)
            return result
        }
        if let accessor = index.listAccessors[item], let slot = index.listReaders[item] {
            push(base)
            push(key)
            recordArguments(item, accessor: accessor)
            body.code.append(.call(index.functions.count + slot))
            let result = allocate(.record(item))
            pop(result)
            return index.managed(result.type) ? try acceptOwned(result, at: id) : result
        }
        if let native = index.nativeUnions[item] {
            return try nativeRead(base, layout: native.layout, keyed: keyed, key: key, at: id)
        }
        cellCall(keyed ? .find : .at, base, key)
        let cell = scalar(.nativeUInt)
        if keyed {
            body.code += [.get(cell.first), .literal(.nativeUInt, 0), .binary(.ne, .nativeUInt), .branch]
        }
        let mark = temporaries.count
        let result = zero(.record(item))
        cellCall(.tag, cell)
        body.code.append(.set(result.first))
        for (field, tags) in index.layouts[result.type]!.payloadGroups {
            testTags(tags, of: result)
            body.code.append(.branch)
            cellCall(try transferCell(field.type, storing: false, at: id), cell)
            pop(project(result, field))
            body.code.append(.end)
        }
        cellCall(.release, cell)
        if index.managed(result.type) { _ = try acceptOwned(result, at: id) }
        return keyed ? try finishOptional(result, mark: mark, at: id) : result
    }

    func storeCell(_ target: Value, key: Value?, item: Value, unique: Bool, at id: NodeID) throws {
        if case .collection(let element, false) = item.type, let key,
           target.type == .collection(item.type.name, keyed: true), let slot = index.arrayMapAccess,
           let accessor = index.listAccessors[element] {
            push(target)
            push(key)
            push(item)
            body.code += [.literal(.bool, unique ? 1 : 0), .literal(.nativeUInt, 0),
                          .call(index.functions.count + accessor), .call(index.functions.count + slot + 2)]
            pop(target)
            return
        }
        if item.type == .string, let key, let slot = index.stringMapAccess {
            push(target)
            push(key)
            push(item)
            body.code += [.literal(.bool, unique ? 1 : 0), .call(index.functions.count + slot + 2)]
            pop(target)
            return
        }
        if case .record(let name) = item.type, let native = index.nativeUnions[name] {
            return nativeStore(target, key: key, item: item, unique: unique, layout: native.layout)
        }
        if let accessor = index.enumAccessors[item.type.name] {
            push(target)
            push(item)
            body.code += [.literal(.nativeUInt, 0), .call(index.functions.count + accessor),
                          .call(index.functions.count + index.enumRead + 1)]
            pop(target)
            return
        }
        if let accessor = index.listAccessors[item.type.name], let slot = index.listReaders[item.type.name] {
            push(target)
            recordArguments(item.type.name, accessor: accessor)
            push(item)
            body.code.append(.call(index.functions.count + slot + 1))
            pop(target)
            return
        }
        let cell = try packCell(item, at: id)
        if let key {
            body.code.append(.literal(.bool, unique ? 1 : 0))
            cellCall(.insert, target, key, cell, scalar(.bool))
        } else {
            cellCall(.append, target, cell)
        }
        pop(target)
    }

    func collectionLiteral(_ id: NodeID, item: String, keyed: Bool) throws -> Value {
        let parts = Array(tree.children(id))
        guard (tree[id].kind == .dictionary) == keyed, parts.count <= 512,
              !keyed || parts.count.isMultiple(of: 2) else {
            throw error(id, "invalid collection literal or too many elements")
        }
        collectionCall(keyed ? .makeMap : .makeList, item: item)
        let result = allocate(.collection(item, keyed: keyed))
        pop(result)
        for i in stride(from: 0, to: parts.count, by: keyed ? 2 : 1) {
            let mark = temporaries.count
            let key = keyed ? try require(parts[i], .string) : nil
            let element = try require(parts[keyed ? i + 1 : i], item == "String" ? .string : .record(item))
            try storeCell(result, key: key, item: element, unique: true, at: id)
            _ = endOperands(mark, preserving: .void)
        }
        return try acceptOwned(result, at: id)
    }
}
