import FTLSCore

extension FileTree {
    // The built-in Array initializer on a literal UTF-8 view has no
    // observable side effects. Preserve access restrictions by reusing
    // the property offset. Other initializers still need lazy storage.
    mutating func lowerLiteralByteArrays() {
        guard !staticProperties.isEmpty else { return }
        var lowered: Set<Int> = []
        for property in staticProperties where !property.isPublic {
            let call = property.value
            guard property.type == nil || property.type == "[UInt8]",
                  self[call].kind == .call, text(call) == "Array", children(call).count == 1,
                  let view = children(call).first, self[view].kind == .member, text(view) == "utf8",
                  let literal = children(view).first, self[literal].kind == .string else { continue }
            let body = append(.block, at: property.offset, children: [call])
            functions.append(Function(name: property.name, offset: property.offset, parameters: [],
                                      result: "[UInt8]", body: body, owner: property.owner, kind: .typeGetter))
            storedGetterOffsets.insert(property.offset)
            lowered.insert(property.offset)
        }
        staticProperties.removeAll { lowered.contains($0.offset) }
    }
}

enum ArrayElement: String, CaseIterable {
    case byte = "[UInt8]", int = "[Int]", bool = "[Bool]", string = "[String]", unicode = "[Unicode.Scalar]"

    var type: ValueType {
        switch self {
        case .unicode: .scalar(.unicode)
        case .byte: .scalar(.u8)
        case .int: .scalar(.nativeInt)
        case .bool: .bool
        case .string: .string
        }
    }

    var integer: Bool { self == .int || self == .byte }

    var prefix: String {
        switch self {
        case .unicode: "ftls1_scalars_"
        case .byte: "ftls1_bytes_"
        case .int: "ftls1_ints_"
        case .bool: "ftls1_bools_"
        case .string: "ftls1_strings_"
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
    case distinctCount

    // Index only the helpers the runtime exports. Only integers support XOR.
    static let entries = ArrayElement.allCases.flatMap { element in
        allCases.filter { $0 != .xor || element.integer }.map { (element, $0) }
    }
    static let slots: [ArrayElement: [ArrayOperation: Int]] = {
        var slots: [ArrayElement: [ArrayOperation: Int]] = [:]
        for (offset, entry) in entries.enumerated() {
            slots[entry.0, default: [:]][entry.1] = StringOperation.allCases.count + offset
        }
        return slots
    }()

    func signature(_ element: ArrayElement) -> Signature {
        let ref = Scalar.nativeUInt, i = Scalar.nativeInt
        let lanes: [Scalar] = element.type.element.map { [$0] } ?? [.u64, .u64]
        switch self {
        case .copy: return Signature(parameters: [ref], result: ref)
        case .release: return Signature(parameters: [ref], result: .void)
        case .make: return Signature(parameters: lanes + [i], result: ref)
        case .count, .distinctCount: return Signature(parameters: [ref], result: i)
        case .get: return Signature(parameters: [ref, i], result: lanes[0], moreResults: Array(lanes.dropFirst()),
                                    swiftString: element == .string)
        case .set, .xor: return Signature(parameters: [ref, i] + lanes, result: ref)
        case .append: return Signature(parameters: [ref] + lanes, result: ref)
        case .removeFirst:
            return Signature(parameters: [ref], result: ref, moreResults: lanes, swiftTuple: true)
        case .concat: return Signature(parameters: [ref, ref], result: ref)
        case .dropFirst: return Signature(parameters: [ref, i], result: ref)
        case .insert: return Signature(parameters: [ref] + lanes + [i], result: ref)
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
    // Recognize an immediate standard Set(sequence) consumer only. The
    // runtime constructs the Set and keeps its representation private.
    func setSequence(_ id: NodeID) -> NodeID? {
        guard index.runtime, tree[id].kind == .call, tree.text(id) == "Set",
              tree.children(id).count == 1, let input = tree.children(id).first,
              tree[input].kind != .argument, local("Set") == nil, localName != "Set",
              localFunctions["Set"] == nil, index.overloads["Set"] == nil, resolve("Set") == nil,
              !index.imports.contains(where: { $0.name == "Set" }) else { return nil }
        return input
    }

    func arrayCall(_ element: ArrayElement, _ op: ArrayOperation, _ inputs: Value...) {
        let slot = ArrayOperation.slots[element]![op]!
        for value in inputs { push(value) }
        body.code.append(.call(index.functions.count + slot))
    }

    // Swift returns a String element at +1, including when the original
    // array is a temporary. Keep both words until the last use.
    func popArrayItem(_ element: ArrayElement) -> Value {
        let item = allocate(element.type)
        pop(item)
        return item
    }

    func arrayItem(_ element: ArrayElement, at id: NodeID) throws -> Value {
        let item = popArrayItem(element)
        return element == .string ? try acceptOwned(item, at: id) : item
    }

    func arraySeed(_ element: ArrayElement) -> Value {
        // All-zero bits are not an empty Swift String.
        element == .string ? smallString("".utf8) : zero(element.type)
    }

    func arrayLiteral(_ id: NodeID, _ element: ArrayElement) throws -> Value {
        let values = tree.children(id)
        return try initializedArray(id, element, count: values.count) { i in
            try self.require(values[values.startIndex + i], element.type)
        }
    }

    func initializedArray(_ id: NodeID, _ element: ArrayElement, count size: Int,
                          itemAt: (Int) throws -> Value) throws -> Value {
        guard size <= 512 else { throw error(id, "array literal exceeds 512 elements") }
        let result = allocate(.array(element))
        let initial = arraySeed(element)
        body.code.append(.literal(.nativeInt, UInt64(size)))
        let count = scalar(.nativeInt)
        arrayCall(element, .make, initial, count)
        pop(result)
        for i in 0..<size {
            let mark = temporaries.count
            let item = try itemAt(i)
            body.code.append(.literal(.nativeInt, UInt64(i)))
            let offset = scalar(.nativeInt)
            arrayCall(element, .set, result, offset, item)
            pop(result)
            _ = endOperands(mark, preserving: .void)
        }
        return try acceptOwned(result, at: id)
    }

    /// Materialize a slice without exposing ArraySlice's storage ABI.
    func materializeArray(_ argument: NodeID, at id: NodeID) throws -> Value {
        let parts = tree.children(argument)
        if tree[argument].kind == .member, ["utf8", "unicodeScalars"].contains(tree.text(argument)), let base = parts.first {
            let string = try require(base, .string)
            let bytes = tree.text(argument) == "utf8"
            stringCall(bytes ? .utf8 : .unicodeScalars, string)
            let result = allocate(.array(bytes ? .byte : .unicode))
            pop(result)
            return try acceptOwned(result, at: id)
        }
        guard tree[argument].kind == .invoke, let method = parts.first,
              tree[method].kind == .member, tree.text(method) == "dropFirst",
              let base = tree.children(method).first, parts.count <= 2 else {
            let source = try expr(argument)
            guard source.type == .string || source.type == .substring || source.type.characters else {
                throw error(id, "expected a character sequence or Array(value.dropFirst(...))")
            }
            // Rebuilding an Array rebases a slice to zero.
            let result = allocate(.characterArray)
            initializeResult(Value(type: .string, first: result.first, count: 2),
                             from: Value(type: .string, first: source.first, count: 2))
            return try acceptOwned(result, at: id)
        }
        let source = try expr(base)
        let distance: Value
        if parts.count == 2 { distance = try require(parts.last!, .scalar(.nativeInt)) }
        else {
            body.code.append(.literal(.nativeInt, 1))
            distance = scalar(.nativeInt)
        }
        let result: Value
        if case .array(let element) = source.type {
            arrayCall(element, .dropFirst, source, distance)
            result = allocate(source.type)
        } else if source.type == .string || source.type == .substring || source.type.characters {
            stringCall(.dropFirst, source, distance)
            result = allocate(.characterArray)
        } else { throw error(base, "expected an array or a character sequence") }
        pop(result)
        return try acceptOwned(result, at: id)
    }

    func characterSubscript(_ base: Value, _ argument: NodeID, at id: NodeID) throws -> Value {
        let int = ValueType.scalar(.nativeInt)
        let origin = base.type == .characterSlice
            ? Value(type: int, first: base.first + 2, count: 1) : zero(int)
        func local(_ position: Value) -> Value {
            if base.type == .characterArray { return position }
            body.code += [.get(position.first), .get(origin.first), .binary(.sub, .nativeInt)]
            return scalar(.nativeInt)
        }
        let op = tree.text(argument)
        let bounds = tree.children(argument)
        let lower: Value, upper: Value
        if tree[argument].kind == .binary, op == "..." || op == "..<" {
            lower = try require(bounds.first!, int)
            upper = local(try require(bounds.last!, int))
        } else if tree[argument].kind == .partialRange, op == "from" {
            lower = try require(bounds.first!, int)
            stringCall(.count, base)
            upper = scalar(.nativeInt)
        } else if tree[argument].kind == .partialRange, op == "before" || op == "through" {
            lower = origin
            upper = local(try require(bounds.first!, int))
        } else {
            stringCall(.characterAt, base, local(try require(argument, int)))
            let result = allocate(.character)
            pop(result)
            return try acceptOwned(result, at: id)
        }
        body.code.append(.literal(.bool, op == "..." || op == "through" ? 1 : 0))
        let inclusive = scalar(.bool)
        stringCall(.characterBounds, base, local(lower), upper, inclusive)
        body.code.append(.get(lower.first))
        let result = allocate(.characterSlice)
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
        let mark = temporaries.count
        let element = try arrayMutation(target, at: id)
        let offset = try require(subscriptID, .scalar(.nativeInt))
        let type = element.type
        let right = try expr(rhs, expected: op == "<<=" || op == ">>=" ? nil : type)
        // Load the current array after both index and RHS evaluation.
        // Keep custom overloads and type diagnostics on the general path.
        if configuration.optimize, op == "^=", element.integer, right.type == type,
           index.overloads["^"] == nil {
            arrayCall(element, .xor, target.value, offset, right)
            pop(target.value)
            _ = endOperands(mark, preserving: .void)
            return
        }
        let updated: Value
        if op == "=" { updated = right }
        else {
            arrayCall(element, .get, target.value, offset)
            let old = try arrayItem(element, at: id)
            updated = try binary(String(op.dropLast()), old, right, at: id)
        }
        guard updated.type == type else { throw error(id, "array element type mismatch") }
        arrayCall(element, .set, target.value, offset, updated)
        pop(target.value)
        _ = endOperands(mark, preserving: .void)
    }
}
