import FTLSCore

// Standalone functions use the private value calling convention. The
// first lane holds count and all element storage belongs to the value.
// Ordinary bindings, arguments and results therefore copy the full array.
extension ValueChecker {
    func inlineLiteral(_ id: NodeID, _ element: ValueType) throws -> Value {
        let parts = tree.children(id)
        guard parts.count <= ValueIndex.arrayCapacity else {
            throw error(id, "array literal exceeds \(ValueIndex.arrayCapacity) elements")
        }
        let array = zero(.inlineArray(element))
        body.code += [.literal(index.integer, UInt64(parts.count)), .set(array.first)]
        let width = index.lanes(element).count
        for (i, part) in parts.enumerated() {
            copy(try require(part, element), to: array.first + 1 + i * width)
        }
        return array
    }

    // The final trap also catches negative indices and a full append.
    private func selectElement(_ array: Value, _ element: ValueType, _ offset: Int,
                               _ use: (Value) -> Void) {
        let width = index.lanes(element).count
        for i in 0..<ValueIndex.arrayCapacity {
            body.code += [.get(offset), .literal(index.integer, UInt64(i)), .binary(.eq, index.integer), .branch]
            use(Value(type: element, first: array.first + 1 + i * width, count: width))
            body.code.append(.alternate)
        }
        body.code.append(.unreachable)
        for _ in 0..<ValueIndex.arrayCapacity { body.code.append(.end) }
    }

    private func checkIndex(_ array: Value, _ offset: Value) {
        body.code += [.get(offset.first), .get(array.first), .binary(.ge, index.integer), .branch, .unreachable, .end]
    }

    func inlineRead(_ array: Value, _ element: ValueType, _ offset: Value, literal: Int? = nil) -> Value {
        checkIndex(array, offset)
        // Constant subscripts still check the live count. Keep small local
        // helpers within the same IR budget without a 32-way selection.
        if let literal, (0..<ValueIndex.arrayCapacity).contains(literal) {
            let width = index.lanes(element).count
            return snapshot(Value(type: element, first: array.first + 1 + literal * width, count: width))
        }
        let result = allocate(element)
        selectElement(array, element, offset.first) { copy($0, to: result.first) }
        return result
    }

    private func checkMutation(_ place: Place, at id: NodeID) throws {
        if predicateInputs.contains(place.value.first) {
            throw error(id, "predicate cannot mutate its input array")
        }
        if localName != nil { throw error(id, "local helpers cannot mutate arrays") }
        guard place.mutable, !inDefault else {
            throw error(id, "expected a mutable array binding")
        }
        try checkRead(place.value, at: id)
    }

    func appendInline(_ target: Place, _ element: ValueType, _ arg: NodeID, at id: NodeID) throws {
        try checkMutation(target, at: id)
        try appendValue(require(arg, element), to: target.value)
    }

    private func appendValue(_ value: Value, to array: Value) {
        let count = array.first
        selectElement(array, value.type, count) { copy(value, to: $0.first) }
        body.code += [.get(count), .literal(index.integer, 1), .binary(.add, index.integer), .set(count)]
    }

    enum ArrayPredicate: String {
        case first, firstIndex, contains, filter, removeAll
    }

    // Evaluate once per visited element, in source order. The predicate
    // reads live captures. Only an accepted element enters the new array.
    func inlinePredicate(_ id: NodeID, _ method: ArrayPredicate, _ source: Value, _ element: ValueType,
                         base: NodeID, evaluate: (Value) throws -> Value) throws -> Value {
        let input = place(base)
        let previous = removingFrom
        if method == .removeAll {
            guard discardedExpression == id, let input else {
                throw error(id, "removeAll requires a mutable array and a discarded result")
            }
            try checkMutation(input, at: id)
            removingFrom = input.value.first
        }
        if let input { predicateInputs.append(input.value.first) }
        defer {
            if input != nil { predicateInputs.removeLast() }
            removingFrom = previous
        }

        let integer = ValueType.scalar(index.integer)
        let result: Value = switch method {
        case .first: zero(.optional(element))
        case .firstIndex: zero(.optional(integer))
        case .contains: zero(.bool)
        case .filter, .removeAll: zero(source.type)
        }
        let offset = zero(integer)
        body.code += [.loop, .get(offset.first), .get(source.first), .binary(.lt, index.integer), .test]
        let item = inlineRead(source, element, offset)
        push(try evaluate(item))
        if method == .removeAll { body.code.append(.not) }
        body.code.append(.branch)
        switch method {
        case .first, .firstIndex, .contains:
            body.code += [.literal(.bool, 1), .set(result.first)]
            if method == .first { copy(item, to: result.first + 1) }
            if method == .firstIndex { copy(offset, to: result.first + 1) }
            body.code.append(.breakLoop)
        case .filter, .removeAll:
            appendValue(item, to: result)
        }
        body.code += [.end, .get(offset.first), .literal(index.integer, 1),
                      .binary(.wrapAdd, index.integer), .set(offset.first), .repeatLoop]
        if method == .removeAll, let input {
            copy(result, to: input.value.first)
            return .void
        }
        return result
    }

    func inlineAssignment(_ lhs: NodeID, _ op: String, _ rhs: NodeID) throws -> Bool {
        let subscriptID = tree[lhs].kind == .member ? tree.children(lhs).first : lhs
        guard let subscriptID, tree[subscriptID].kind == .subscriptCall,
              let base = tree.children(subscriptID).first, let place = place(base),
              case .inlineArray(let element) = place.value.type else { return false }
        try checkMutation(place, at: lhs)
        let parts = tree.children(subscriptID)
        guard parts.count == 2, let arg = parts.last, tree[arg].kind != .argument else {
            throw error(lhs, "expected one unlabeled array index")
        }
        var field: Field?
        if lhs != subscriptID {
            guard let member = visibleField(tree.text(lhs), in: element), member.mutable else {
                throw error(lhs, "expected a mutable stored element field")
            }
            field = member
        }
        let type = field?.type ?? element
        let offset = try require(arg, .scalar(index.integer))
        let right = try expr(rhs, expected: op == "<<=" || op == ">>=" ? nil : type)
        let array = place.value
        let value: Value
        if op == "=" {
            checkIndex(array, offset)
            value = right
        } else {
            let old = inlineRead(array, element, offset)
            let left = field.map { project(old, $0) } ?? old
            value = try binary(String(op.dropLast()), left, right, at: lhs)
        }
        guard value.type == type else { throw error(lhs, "array assignment type mismatch") }
        selectElement(array, element, offset.first) { copy(value, to: $0.first + (field?.first ?? 0)) }
        return true
    }
}
