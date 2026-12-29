import FTLSCore

/// Nonescaping, nonrecursive local functions with immutable local captures
/// and a terminal return. Standalone helpers can also share scalar
/// locals and read array storage. A range may return early through a guard.
/// Void helpers can also conditionally update a captured dictionary.
/// Check once at declaration and splice the short template at direct calls. Parameter slots are assigned only after all
/// arguments have been evaluated, so nested calls can reuse the same slots.
struct LocalFunction {
    let parameters: [Value]
    let arrayReads: Set<Int>
    let code: [Instruction]
    let result: Value
}

extension ValueChecker {
    func callLocal(_ fn: LocalFunction, _ inputs: [Value], at id: NodeID) throws -> Value {
        if let removingFrom, fn.arrayReads.contains(removingFrom) {
            throw error(id, "overlapping access to array in removeAll predicate")
        }
        for (input, parameter) in zip(inputs, fn.parameters) { copy(input, to: parameter.first) }
        body.code += fn.code
        let result = snapshot(fn.result)
        return index.managed(result.type) ? try acceptOwned(result, at: id) : result
    }

    func declareLocal(_ id: NodeID) throws {
        let parts = tree.children(id)
        let name = tree.text(id)
        guard localFunctions[name] == nil, local(name) == nil,
              let type = resolve(tree.text(parts[parts.endIndex - 2])) else {
            throw error(id, "expected a unique local function with a result type")
        }
        // Keep mutable names visible for shadowing even when access
        // is forbidden. Filtering them could expose an older
        // binding of the same name.
        let saved = (scopes, receiver, localFunctions)
        guard localName == nil else { throw error(id, "nested local declarations are unsupported") }
        localName = name
        localProcedure = type == .void
        for scope in scopes {
            for capture in scope.values where capture.mutable {
                if index.standalone, case .scalar = capture.value.type { continue }
                if localProcedure, case .collection(_, true) = capture.value.type { continue }
                forbiddenCaptures.formUnion(capture.value.slots)
            }
        }
        defer {
            localProcedure = false
            localExpression = false
            localName = nil
            localArrayReads.removeAll(keepingCapacity: true)
            forbiddenCaptures.removeAll(keepingCapacity: true)
        }
        scopes.append([:])
        // Direct local calls share self's slots. Initializers have
        // additional definite-initialization rules and cannot capture it.
        if info.initializer { receiver = nil }
        localFunctions = [:]
        var params: [Value] = []
        for p in parts.dropLast(2) {
            let children = tree.children(p)
            guard children.count == 1, let type = resolve(tree.text(children.first!)), type != .void else {
                throw error(id, "expected unlabeled local parameters without defaults")
            }
            let value = allocate(type)
            try bind(p, value, mutable: false)
            params.append(value)
        }
        let result = allocate(type)
        let start = body.code.count
        if localProcedure {
            // Permit one guarded write with no control transfer out of the
            // template. The normal branch cleanup releases bound payloads.
            let items = tree.children(parts.last!)
            guard items.count == 1, let branch = items.first, tree[branch].kind == .branch,
                  tree.children(branch).count == 2, let arm = tree.children(branch).last,
                  tree.children(arm).count == 1, let write = tree.children(arm).first,
                  tree[write].kind == .assign, let lhs = tree.children(write).first,
                  tree[lhs].kind == .subscriptCall else {
                throw error(id, "expected a conditional subscript assignment in a local procedure")
            }
            localExpression = true
            _ = try statements(parts.last!)
        } else if index.managed(type) {
            // A single return has one cleanup path. Move or retain the
            // result before releasing any other owned intermediates.
            let statements = tree.children(parts.last!)
            guard statements.count == 1, let exit = statements.first,
                  let expression = tree[exit].kind == .exit ? tree.children(exit).first : exit else {
                throw error(id, "expected one return for a managed local function")
            }
            localExpression = true
            let mark = temporaries.count
            initializeResult(result, from: try require(expression, type))
            _ = endOperands(mark, preserving: .void)
        } else if try !statements(parts.last!, localResult: result) {
            throw error(id, "local function needs a final return")
        }
        guard body.code.count - start <= 512 else {
            throw error(id, "local function needs a final return and at most 512 IR instructions")
        }
        let code = Array(body.code[start...])
        body.code.removeSubrange(start...)
        (scopes, receiver, localFunctions) = saved
        localFunctions[name] = LocalFunction(parameters: params, arrayReads: localArrayReads, code: code, result: result)
    }
}
