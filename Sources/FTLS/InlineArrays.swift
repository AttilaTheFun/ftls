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

    func inlineRead(_ array: Value, _ element: ValueType, _ offset: Value) -> Value {
        checkIndex(array, offset)
        let result = allocate(element)
        selectElement(array, element, offset.first) { copy($0, to: result.first) }
        return result
    }

    private func checkMutation(_ place: Place, at id: NodeID) throws {
        guard place.mutable, !inDefault, localName == nil else {
            throw error(id, "expected a mutable array binding")
        }
        try checkRead(place.value, at: id)
    }

    func appendInline(_ target: Place, _ element: ValueType, _ arg: NodeID, at id: NodeID) throws {
        try checkMutation(target, at: id)
        let value = try require(arg, element)
        let count = target.value.first
        selectElement(target.value, element, count) { copy(value, to: $0.first) }
        body.code += [.get(count), .literal(index.integer, 1), .binary(.add, index.integer), .set(count)]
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
