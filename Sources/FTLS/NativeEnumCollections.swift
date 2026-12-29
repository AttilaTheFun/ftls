import FTLSCore

extension ImportedFunction {
    init(payload symbol: String, _ abi: Signature) {
        module = "<runtime>"
        self.symbol = symbol
        name = symbol
        labels = []
        stringParameters = []
        signature = abi
    }
}

extension CellOperation {
    // The last argument of each generic helper is the element metadata.
    var nativeSignature: Signature? {
        let word = Scalar.nativeUInt
        switch self {
        case .append: return Signature(parameters: [word, word, word, word, word], result: word)
        case .insert: return Signature(parameters: [word, .u64, .u64, word, word, word, .bool, word], result: word)
        case .at, .find:
            return Signature(parameters: signature.parameters + [word], result: word, moreResults: [word, word], swiftTuple: true)
        case .makeList, .makeMap, .copyList, .copyMap, .dropList, .dropMap, .countList, .countMap,
             .equalList, .equalMap, .keys:
            return Signature(parameters: signature.parameters + [word], result: signature.result)
        default: return nil
        }
    }
}

extension ValueChecker {
    func collectionCall(_ op: CellOperation, item: String) {
        if item.first == "[", let slot = index.nativeOperations[op], let metadata = index.arrayMapAccess,
           let accessor = index.listAccessors[String(item.dropFirst().dropLast())] {
            body.code += [.literal(.nativeUInt, 0), .call(index.functions.count + accessor),
                          .call(index.functions.count + metadata), .call(index.functions.count + slot)]
        } else if item == "String", let metadata = index.stringMapAccess, let slot = index.nativeOperations[op] {
            body.code += [.call(index.functions.count + metadata), .call(index.functions.count + slot)]
        } else if let accessor = index.nativeUnions[item]?.accessor ?? index.listAccessors[item] ?? index.enumAccessors[item], let slot = index.nativeOperations[op] {
            // The metadata response's second register (state) is unused.
            body.code += [.literal(.nativeUInt, 0), .call(index.functions.count + accessor),
                          .call(index.functions.count + slot)]
        } else {
            body.code.append(.call(index.functions.count + op.slot))
        }
    }

    func nativeRead(_ base: Value, layout: UnionLayout, keyed: Bool, key: Value, at id: NodeID) throws -> Value {
        push(base)
        push(key)
        collectionCall(keyed ? .find : .at, item: layout.name)
        let tag = scalar(.nativeUInt)
        let high = scalar(.nativeUInt)
        let low = scalar(.nativeUInt)
        if keyed {
            body.code += [.get(tag.first), .literal(.nativeUInt, 255), .binary(.ne, .nativeUInt), .branch]
        }
        let mark = temporaries.count
        let result = zero(.record(layout.name))
        let fields = index.payloads[result.type]!
        for (abi, ordinal) in layout.order.enumerated() {
            let representation = layout.representation(abi)
            body.code += [.get(tag.first), .literal(.nativeUInt, UInt64(representation.tag)), .binary(.eq, .nativeUInt)]
            if let index = representation.index {
                body.code += [.get(low.first), .literal(.nativeUInt, UInt64(index)), .binary(.eq, .nativeUInt),
                              .binary(.bitAnd, .bool)]
            }
            body.code += [.branch, .literal(.i32, UInt64(ordinal)), .set(result.first)]
            if let field = fields[ordinal] {
                push(low)
                switch field.type {
                case .string: push(high)
                case .scalar(.f64): body.code.append(.call(index.functions.count + index.payloadDouble))
                case .bool: body.code += [.literal(.nativeUInt, 1), .binary(.bitAnd, .nativeUInt)]
                default: break
                }
                pop(project(result, field))
            }
            body.code.append(.end)
        }
        _ = try acceptOwned(result, at: id)
        return keyed ? try finishOptional(result, mark: mark, at: id) : result
    }

    func nativeStore(_ target: Value, key: Value?, item: Value, unique: Bool, layout: UnionLayout) {
        let low = zero(.scalar(.nativeUInt))
        let high = zero(.scalar(.nativeUInt))
        let tag = zero(.scalar(.nativeUInt))
        let fields = index.payloads[item.type]!
        for (abi, ordinal) in layout.order.enumerated() {
            testTags([ordinal], of: item)
            let representation = layout.representation(abi)
            body.code += [.branch, .literal(.nativeUInt, UInt64(representation.tag)), .set(tag.first)]
            if let index = representation.index {
                body.code += [.literal(.nativeUInt, UInt64(index)), .set(low.first)]
            }
            if let field = fields[ordinal] {
                push(project(item, field))
                switch field.type {
                case .string: pop(high)
                case .scalar(.f64): body.code.append(.call(index.functions.count + index.payloadBits))
                default: break
                }
                pop(low)
            }
            body.code.append(.end)
        }
        push(target)
        if let key { push(key) }
        push(low)
        push(high)
        push(tag)
        if key != nil { body.code.append(.literal(.bool, unique ? 1 : 0)) }
        collectionCall(key == nil ? .append : .insert, item: layout.name)
        pop(target)
    }
}
