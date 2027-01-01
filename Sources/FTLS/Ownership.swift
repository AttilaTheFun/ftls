import FTLSCore

extension ValueChecker {
    /// Only initialized owners enter the cleanup stacks. Parameters are
    /// borrowed, mutable self transfers its reference back to the caller,
    /// and a return transfers an independent +1, including private calls.
    func acceptOwned(_ value: Value, at id: NodeID) throws -> Value {
        guard localName == nil || localExpression, !inDefault else {
            throw error(id, "owned temporaries in local functions and defaults are unsupported")
        }
        temporaries.append(value)
        return value
    }

    /// A simple projection is borrowed. Never transfer the whole parent
    /// to a field which merely begins at the same lane.
    func consumeTemporary(_ value: Value) -> Bool {
        guard let last = temporaries.last, last.first == value.first, last.type == value.type else { return false }
        temporaries.removeLast()
        return true
    }

    /// The copy operation replaces a newly copied bit pattern with a
    /// Swift-owned reference. Never release the borrowed pattern first.
    func manage(_ value: Value, copy: Bool) {
        guard index.managed(value.type) else { return }
        if value.type == .fixedInteger {
            push(value)
            integerCall(copy ? .copy : .release)
            if copy { pop(value) }
            return
        }
        switch value.type {
        case .recordCallback:
            // The code pointer is not an owner. A thin function may have
            // a null context even when the optional is present.
            body.code.append(.get(value.first + 1))
            let operation = copy ? index.retainObject : index.releaseObject
            body.code.append(.call(index.functions.count + operation))
            if copy { body.code.append(.set(value.first + 1)) }
        case .object:
            push(value)
            let operation = copy ? index.retainObject : index.releaseObject
            body.code.append(.call(index.functions.count + operation))
            if copy { pop(value) }
        case .string:
            stringCall(copy ? .copy : .release, value)
            if copy { pop(value) }
        case .stringSet:
            stringCall(copy ? .setCopy : .setRelease, value)
            if copy { pop(value) }
        case .collection(_, let keyed):
            cellCall(copy ? (keyed ? .copyMap : .copyList) : (keyed ? .dropMap : .dropList), value)
            if copy { pop(value) }
        case .array(let element):
            arrayCall(element, copy ? .copy : .release, value)
            if copy { pop(value) }
        case .optional(let payload):
            body.code += [.get(value.first), .branch]
            manage(Value(type: payload, first: value.first + 1, count: value.count - 1), copy: copy)
            body.code.append(.end)
        case .tuple(let elements):
            var first = value.first
            for element in elements {
                let width = index.lanes(element.type).count
                manage(Value(type: element.type, first: first, count: width), copy: copy)
                first += width
            }
        case .record:
            if let groups = index.layouts[value.type]?.payloadGroups, !groups.isEmpty {
                for (payload, tags) in groups where index.managed(payload.type) {
                    testTags(tags, of: value)
                    body.code.append(.branch)
                    manage(project(value, payload), copy: copy)
                    body.code.append(.end)
                }
                return
            }
            for field in index.layouts[value.type]!.fields where index.managed(field.type) {
                manage(project(value, field), copy: copy)
            }
        default: break
        }
    }

    /// A stored array subscript evaluates its index before loading the
    /// receiver. Swift observes the new array in a[a.removeFirst()].
    /// Keep the local's slots until the scalar operation pushes them.
    /// Computed receivers still evaluate once before the index.
    func scalarReceiver(_ id: NodeID, allowString: Bool = false) throws -> Value {
        if tree[id].kind == .reference, let owner = local(tree.text(id)),
           owner.value.type.isArray || (allowString && owner.value.type == .string) {
            try checkRead(owner.value, at: id)
            return owner.value
        }
        return try expr(id)
    }

    func ownedCopy(_ value: Value) -> Value {
        let result = snapshot(value)
        manage(result, copy: true)
        return result
    }

    /// A child may give us a borrowed field of a temporary, as in
    /// make().name. Keep the field alive before destroying the parent.
    func endOperands(_ mark: Int, preserving value: Value) -> Value {
        guard temporaries.count > mark else { return value }
        let transfer = consumeTemporary(value)
        let projectsTemporary = !transfer && index.managed(value.type)
            && temporaries[mark...].contains { $0.slots.contains(value.first) }
        let result = projectsTemporary ? ownedCopy(value) : value
        while temporaries.count > mark {
            manage(temporaries.removeLast(), copy: false)
        }
        if transfer || projectsTemporary { temporaries.append(result) }
        return result
    }

    /// Normalize ownership on both sides of a branch before the join.
    func initializeResult(_ target: Value, from value: Value) {
        copy(value, to: target.first)
        if index.managed(value.type), !consumeTemporary(value) { manage(target, copy: true) }
    }

    func binding(_ value: Value, at id: NodeID) throws -> Value {
        guard index.managed(value.type) else { return snapshot(value) }
        guard localName == nil || localProcedure else { throw error(id, "owned bindings in local functions are unsupported") }
        let result = consumeTemporary(value) ? value : ownedCopy(value)
        owners.append(result)
        return result
    }

    func releaseOwners(from mark: Int = 0) {
        for value in owners[mark...].reversed() { manage(value, copy: false) }
    }

    /// The throwing edge owns its error independently. Keep the stacks
    /// intact while emitting cleanup so the normal edge still owns them.
    func propagate(_ error: Value) {
        for value in temporaries.reversed() { manage(value, copy: false) }
        releaseOwners()
        body.code += [.literal(.nativeUInt, 0), .get(error.first), .exit]
    }
}
