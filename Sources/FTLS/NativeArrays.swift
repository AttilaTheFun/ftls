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
    case copy, release, make, count, get, set, append, removeFirst, equal, concat, dropFirst, insert, xor

    // Index only the helpers the runtime exports. Bool has no integer XOR.
    static let entries = ArrayElement.allCases.flatMap { element in
        allCases.filter { $0 != .xor || element != .bool }.map { (element, $0) }
    }
    static let slots: [ArrayElement: [ArrayOperation: Int]] = {
        var slots: [ArrayElement: [ArrayOperation: Int]] = [:]
        for (offset, entry) in entries.enumerated() {
            slots[entry.0, default: [:]][entry.1] = StringOperation.allCases.count + offset
        }
        return slots
    }()

    func signature(_ element: ArrayElement) -> Signature {
        let unit = element.scalar, ref = Scalar.nativeUInt, i = Scalar.nativeInt
        switch self {
        case .copy: return Signature(parameters: [ref], result: ref)
        case .release: return Signature(parameters: [ref], result: .void)
        case .make: return Signature(parameters: [unit, i], result: ref)
        case .count: return Signature(parameters: [ref], result: i)
        case .get: return Signature(parameters: [ref, i], result: unit)
        case .set, .xor: return Signature(parameters: [ref, i, unit], result: ref)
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
        let slot = ArrayOperation.slots[element]![op]!
        for value in inputs { push(value) }
        body.code.append(.call(index.functions.count + slot))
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
        return try acceptOwned(result, at: id)
    }

    /// Materialize a slice without exposing ArraySlice's storage ABI.
    func materializeArray(_ argument: NodeID, at id: NodeID) throws -> Value {
        let parts = tree.children(argument)
        if tree[argument].kind == .member, tree.text(argument) == "utf8", let base = parts.first {
            let string = try require(base, .string)
            stringCall(.utf8, string)
            let result = allocate(.array(.byte))
            pop(result)
            return try acceptOwned(result, at: id)
        }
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
        return try acceptOwned(result, at: id)
    }

    func arrayMutation(_ place: Place, at id: NodeID) throws -> ArrayElement {
        guard place.mutable, case .array(let element) = place.value.type,
              !inDefault, localName == nil else { throw error(id, "expected a mutable array binding") }
        try checkRead(place.value, at: id)
        return element
    }

    func arrayWrite(_ target: Place, _ subscriptID: NodeID, _ op: String, _ rhs: NodeID, at id: NodeID) throws {
        let element = try arrayMutation(target, at: id)
        let offset = try require(subscriptID, .scalar(.nativeInt))
        let type = ValueType.scalar(element.scalar)
        let right = try expr(rhs, expected: op == "<<=" || op == ">>=" ? nil : type)
        // Load the current array after both index and RHS evaluation.
        // Keep custom overloads and type diagnostics on the general path.
        if configuration.optimize, op == "^=", element != .bool, right.type == type,
           index.overloads["^"] == nil {
            arrayCall(element, .xor, target.value, offset, right)
            pop(target.value)
            return
        }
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
