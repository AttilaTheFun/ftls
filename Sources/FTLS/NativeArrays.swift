import FTLSCore

enum ArrayElement: String, CaseIterable {
    case byte = "[UInt8]", int = "[Int]", bool = "[Bool]"

    var scalar: Scalar {
        switch self {
        case .byte: .u8
        case .int: .nativeInt
        case .bool: .bool
        }
    }

    var prefix: String {
        switch self {
        case .byte: "ftls1_bytes_"
        case .int: "ftls1_ints_"
        case .bool: "ftls1_bools_"
        }
    }
}

extension ValueType {
    var isArray: Bool {
        if case .array = self { return true }
        return false
    }
}

enum ArrayOperation: String, CaseIterable {
    case copy, release, make, count, get, set, append, removeFirst, equal, concat, dropFirst, insert

    func signature(_ element: ArrayElement) -> Signature {
        let unit = element.scalar, ref = Scalar.nativeUInt, i = Scalar.nativeInt
        switch self {
        case .copy: return Signature(parameters: [ref], result: ref)
        case .release: return Signature(parameters: [ref], result: .void)
        case .make: return Signature(parameters: [unit, i], result: ref)
        case .count: return Signature(parameters: [ref], result: i)
        case .get: return Signature(parameters: [ref, i], result: unit)
        case .set: return Signature(parameters: [ref, i, unit], result: ref)
        case .append: return Signature(parameters: [ref, unit], result: ref)
        case .removeFirst:
            return Signature(parameters: [ref], result: ref, moreResults: [unit], swiftPair: true)
        case .concat: return Signature(parameters: [ref, ref], result: ref)
        case .dropFirst: return Signature(parameters: [ref, i], result: ref)
        case .insert: return Signature(parameters: [ref, unit, i], result: ref)
        case .equal: return Signature(parameters: [ref, ref], result: .bool)
        }
    }
}

extension ImportedFunction {
    init(array element: ArrayElement, _ op: ArrayOperation) {
        module = "<runtime>"
        name = element.prefix + op.rawValue
        symbol = name
        labels = []
        stringParameters = []
        signature = op.signature(element)
    }
}

extension ValueChecker {
    func arrayCall(_ element: ArrayElement, _ op: ArrayOperation, _ inputs: Value...) {
        let slot = StringOperation.allCases.count
            + ArrayElement.allCases.firstIndex(of: element)! * ArrayOperation.allCases.count
            + ArrayOperation.allCases.firstIndex(of: op)!
        for value in inputs { push(value) }
        body.code.append(.call(index.functions.count + slot))
    }

    /// Evaluation of each expression owns its operand temporaries. Only
    /// the result may escape to the enclosing expression, binding or
    /// return. Control-flow joins transfer one +1 along each incoming edge.
    func acceptOwnedArray(_ value: Value, at id: NodeID) throws -> Value {
        guard localName == nil, !inDefault else {
            throw error(id, "owned arrays in local functions and defaults are unsupported")
        }
        temporaryArrays.append(value)
        return value
    }

    func consumeTemporary(_ value: Value) -> Bool {
        guard value.type.isArray, temporaryArrays.last?.first == value.first else { return false }
        temporaryArrays.removeLast()
        return true
    }

    func endArrayOperands(_ mark: Int, preserving value: Value) {
        guard temporaryArrays.count > mark else { return }
        let transfer = consumeTemporary(value)
        while temporaryArrays.count > mark {
            let operand = temporaryArrays.removeLast()
            if case .array(let element) = operand.type { arrayCall(element, .release, operand) }
        }
        if transfer { temporaryArrays.append(value) }
    }

    func initializeResult(_ target: Value, from value: Value) {
        if case .array(let element) = value.type, !consumeTemporary(value) {
            arrayCall(element, .copy, value)
            pop(target)
        } else { copy(value, to: target.first) }
    }

    func arrayBinding(_ value: Value, at id: NodeID) throws -> Value {
        guard case .array(let element) = value.type else { return snapshot(value) }
        guard localName == nil else { throw error(id, "array bindings in local functions are unsupported") }
        let binding: Value
        if consumeTemporary(value) {
            binding = value
        } else {
            arrayCall(element, .copy, value)
            binding = allocate(value.type)
            pop(binding)
        }
        ownedArrays.append(binding)
        return binding
    }

    func releaseArrays(from mark: Int = 0) {
        for value in ownedArrays[mark...].reversed() {
            if case .array(let element) = value.type { arrayCall(element, .release, value) }
        }
    }

    func arrayLiteral(_ id: NodeID, _ element: ArrayElement) throws -> Value {
        let values = tree.children(id)
        guard values.count <= 512 else { throw error(id, "array literal exceeds 512 elements") }
        let result = allocate(.array(element))
        let initial = zero(.scalar(element.scalar))
        body.code.append(.literal(.nativeInt, UInt64(values.count)))
        let count = scalar(.nativeInt)
        arrayCall(element, .make, initial, count)
        pop(result)
        for (i, child) in values.enumerated() {
            let item = try require(child, .scalar(element.scalar))
            body.code.append(.literal(.nativeInt, UInt64(i)))
            let offset = scalar(.nativeInt)
            arrayCall(element, .set, result, offset, item)
            pop(result)
        }
        return try acceptOwnedArray(result, at: id)
    }

    /// Materialize a slice without exposing ArraySlice's storage ABI.
    func materializeArray(_ argument: NodeID, at id: NodeID) throws -> Value {
        let parts = tree.children(argument)
        guard tree[argument].kind == .invoke, let method = parts.first,
              tree[method].kind == .member, tree.text(method) == "dropFirst",
              let base = tree.children(method).first, parts.count <= 2 else {
            throw error(id, "expected Array(value.dropFirst(...))")
        }
        let source = try expr(base)
        guard case .array(let element) = source.type else { throw error(base, "expected an array") }
        let distance: Value
        if parts.count == 2 { distance = try require(parts.last!, .scalar(.nativeInt)) }
        else {
            body.code.append(.literal(.nativeInt, 1))
            distance = scalar(.nativeInt)
        }
        arrayCall(element, .dropFirst, source, distance)
        let result = allocate(source.type)
        pop(result)
        return try acceptOwnedArray(result, at: id)
    }

    func arrayMutation(_ place: Place, at id: NodeID) throws -> ArrayElement {
        guard place.mutable, case .array(let element) = place.value.type,
              !inDefault, localName == nil else { throw error(id, "expected a mutable array binding") }
        try checkRead(place.value, at: id)
        // A raw snapshot taken to evaluate an earlier argument is borrowed.
        // Refuse to invalidate its owner while it might still be live.
        guard !borrowedArrays.contains(place.value.first) else {
            throw error(id, "split the array read and mutation into separate statements")
        }
        return element
    }

    func arrayWrite(_ target: Place, _ subscriptID: NodeID, _ op: String, _ rhs: NodeID, at id: NodeID) throws {
        let element = try arrayMutation(target, at: id)
        let offset = try require(subscriptID, .scalar(.nativeInt))
        let type = ValueType.scalar(element.scalar)
        let right = try expr(rhs, expected: op == "<<=" || op == ">>=" ? nil : type)
        let updated: Value
        if op == "=" { updated = right }
        else {
            arrayCall(element, .get, target.value, offset)
            let old = scalar(element.scalar)
            updated = try binary(String(op.dropLast()), old, right, at: id)
        }
        guard updated.type == type else { throw error(id, "array element type mismatch") }
        arrayCall(element, .set, target.value, offset, updated)
        pop(target.value)
    }
}
