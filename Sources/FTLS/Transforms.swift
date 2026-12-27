import FTLSCore

extension ValueChecker {
    /// A nonescaping, single-expression closure is checked once in the
    /// caller's scopes. Bind the parameter to the borrowed payload or to
    /// the current element. No function object or capture box escapes.
    func transform(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let parts = tree.children(id)
        let member = parts.first!, expression = parts.last!
        guard let base = tree.children(member).first else { throw error(id, "missing transform receiver") }
        let flat = tree.text(member) == "flatMap"
        let source = try expr(base)
        let name = tree.text(id)
        var nodes = [expression]
        var implicit = false
        while let node = nodes.popLast() {
            if tree[node].kind == .reference, tree.text(node) == "$0" { implicit = true }
            if tree[node].kind == .transform {
                // A nested closure introduces its own shorthand scope.
                nodes.append(tree.children(node).first!)
            } else { nodes.append(contentsOf: tree.children(node)) }
        }
        guard implicit == (name == "$0") else {
            throw error(id, "use one named closure parameter or a shorthand argument")
        }
        let mark = temporaries.count
        scopes.append([:])
        defer { scopes.removeLast() }
        switch source.type {
        case .optional(let payload):
            let input = Value(type: payload, first: source.first + 1, count: source.count - 1)
            scopes[scopes.count - 1][name] = Place(value: input, mutable: false)
            body.code += [.get(source.first), .branch]
            let context = flat ? expected : expected?.payload
            let value = try expr(expression, expected: context)
            guard value.type != .void, flat == (value.type != value.type.payload) else {
                throw error(id, flat ? "flatMap requires an optional result" : "expected a nonoptional map result")
            }
            let result = allocate(.optional(value.type.payload))
            if flat { initializeResult(result, from: value) }
            else {
                body.code += [.literal(.bool, 1), .set(result.first)]
                initializeResult(Value(type: value.type, first: result.first + 1, count: value.count), from: value)
            }
            _ = endOperands(mark, preserving: .void)
            body.code.append(.alternate)
            for i in result.slots { body.code += [.literal(body.locals[i], 0), .set(i)] }
            body.code.append(.end)
            return index.managed(result.type) ? try acceptOwned(result, at: id) : result
        case .array(let element) where !flat:
            let i = zero(.scalar(.nativeInt))
            arrayCall(element, .count, source)
            let count = scalar(.nativeInt)
            let start = body.code.count
            body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
            arrayCall(element, .get, source, i)
            let item = scalar(element.scalar)
            scopes[scopes.count - 1][name] = Place(value: item, mutable: false)
            let context: ValueType?
            if case .array(let result) = expected?.payload { context = .scalar(result.scalar) }
            else { context = nil }
            let value = try expr(expression, expected: context)
            guard let output = ArrayElement.allCases.first(where: { .scalar($0.scalar) == value.type }) else {
                throw error(expression, "unsupported array map result")
            }
            // Allocate exactly once, before the loop, after inferring
            // the result type from the checked closure.
            let loop = Array(body.code[start...])
            body.code.removeLast(loop.count)
            let result = allocate(.array(output))
            arrayCall(output, .make, zero(.scalar(output.scalar)), count)
            pop(result)
            body.code += loop
            arrayCall(output, .set, result, i, value)
            pop(result)
            _ = endOperands(mark, preserving: .void)
            body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                          .set(i.first), .repeatLoop]
            return try acceptOwned(result, at: id)
        default: throw error(id, "expected optional map, optional flatMap or array map")
        }
    }
}
