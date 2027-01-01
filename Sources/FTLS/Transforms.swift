import FTLSCore

extension ValueChecker {
    /// Finish a present branch, transferring any owned payload into its
    /// result before unwinding temporaries. The absent branch skips the
    /// entire suffix and yields nil. Optional results stay single-layer.
    func finishOptional(_ value: Value, mark: Int, at id: NodeID) throws -> Value {
        guard value.type != .void else { throw error(id, "optional Void is unsupported") }
        let result = allocate(.optional(value.type.payload))
        if case .optional = value.type { initializeResult(result, from: value) }
        else {
            body.code += [.literal(.bool, 1), .set(result.first)]
            initializeResult(Value(type: value.type, first: result.first + 1, count: value.count), from: value)
        }
        _ = endOperands(mark, preserving: .void)
        body.code.append(.alternate)
        for i in result.slots { body.code += [.literal(body.locals[i], 0), .set(i)] }
        body.code.append(.end)
        return index.managed(result.type) ? try acceptOwned(result, at: id) : result
    }

    /// The synthesized CaseIterable list follows declaration order. Fuse
    /// an immediate projection without constructing an array of enum tags.
    private func rawCaseProjection(_ base: NodeID, parameter: String, body: NodeID, at id: NodeID) throws -> Value? {
        guard index.runtime, tree.text(base) == "allCases",
              tree[body].kind == .member, tree.text(body) == "rawValue",
              let root = tree.children(body).first, tree[root].kind == .reference,
              tree.text(root) == parameter else { return nil }
        let type: ValueType?
        if tree[base].kind == .member, let qualifier = tree.children(base).first {
            type = staticBase(qualifier)
        } else if tree[base].kind == .reference, local("allCases") == nil, info.function.kind == .typeGetter {
            type = info.owner
        } else { return nil }
        guard let type, index.enumAccessors[type.name] == nil, index.caseIterableEnums.contains(type), let names = index.stringRawValues[type] else {
            return nil
        }
        return try initializedArray(id, .string, count: names.count) { i in
            try self.stringValue(names[i], at: id)
        }
    }

    // A pure key comparison can run as each compactMap result arrives.
    // Keep the first maximum and release the previous winner on replacement.
    private func maximumPair(_ input: NodeID, comparison: NodeID, at id: NodeID) throws -> Value {
        let parts = tree.children(input)
        let operands = tree.children(comparison)
        func key(_ node: NodeID, _ argument: String) -> Bool {
            guard tree[node].kind == .member, tree.text(node) == "0",
                  let ref = tree.children(node).first else { return false }
            return tree[ref].kind == .reference && tree.text(ref) == argument
        }
        guard tree[input].kind == .transform, parts.count == 2, let method = parts.first,
              tree[method].kind == .reference, tree.text(method) == "compactMap",
              let receiver, case .collection(let item, false) = receiver.value.type,
              tree.text(id) == "$0", tree[comparison].kind == .binary, tree.text(comparison) == "<",
              operands.count == 2, key(operands.first!, "$0"), key(operands.last!, "$1")
        else { throw error(id, "expected compactMap and an ascending first-element comparison") }
        let pair = ValueType.tuple([TupleElement(label: nil, type: .scalar(.nativeInt)),
                                    TupleElement(label: nil, type: .string)])
        let result = zero(.optional(pair))
        try forEachElement(receiver.value, item: item, at: id) { element in
            scopes.append([tree.text(input): Place(value: element, mutable: false)])
            defer { scopes.removeLast() }
            let candidate = try require(parts.last!, result.type)
            body.code += [.get(candidate.first), .branch, .get(result.first), .not,
                          .get(result.first + 1), .get(candidate.first + 1), .binary(.lt, .nativeInt),
                          .binary(.bitOr, .bool), .branch]
            manage(result, copy: false)
            copy(candidate, to: result.first)
            manage(result, copy: true)
            body.code += [.end, .end]
        }
        return try acceptOwned(result, at: id)
    }

    // Evaluate the source before the comparisons. The first element wins
    // ties, and the comparison never observes an uninitialized payload.
    private func maximumRecord(_ source: Value, item: String, comparison: NodeID, at id: NodeID) throws -> Value {
        guard tree.text(id) == "$0" else { throw error(id, "expected shorthand max comparison") }
        let result = zero(.optional(.record(item)))
        let best = Value(type: .record(item), first: result.first + 1, count: result.count - 1)
        let replace = allocate(.bool)
        try forEachElement(source, item: item, at: id) { candidate in
            body.code += [.literal(.bool, 1), .set(replace.first), .get(result.first), .branch]
            let mark = temporaries.count
            scopes.append(["$0": Place(value: best, mutable: false), "$1": Place(value: candidate, mutable: false)])
            defer { scopes.removeLast() }
            let ordered = try require(comparison, .bool)
            copy(ordered, to: replace.first)
            _ = endOperands(mark, preserving: .void)
            body.code += [.end, .get(replace.first), .branch]
            manage(result, copy: false)
            copy(candidate, to: best.first)
            manage(best, copy: true)
            body.code += [.literal(.bool, 1), .set(result.first), .end]
        }
        return try acceptOwned(result, at: id)
    }

    // ArraySlice keeps the indices of the original array. Visit the
    // original elements starting at one, without rebasing split offsets.
    private func droppedArrayInput(_ id: NodeID) -> NodeID? {
        guard index.runtime, tree[id].kind == .invoke, tree.children(id).count == 1,
              let method = tree.children(id).first, tree[method].kind == .member,
              tree.text(method) == "dropFirst", let base = tree.children(method).first else { return nil }
        if let type = hint(base), type.isArray || type == .splitParts { return base }
        if tree[base].kind == .array { return base }
        guard tree[base].kind == .invoke, let split = tree.children(base).first,
              tree[split].kind == .member, tree.text(split) == "split",
              let last = tree.children(base).last, tree[last].kind == .argument,
              tree.text(last) == "omittingEmptySubsequences" else { return nil }
        return base
    }

    // Array.prefix(_:) preserves the original zero-based indices. A
    // predicate can iterate the bounded source without materializing
    // an ArraySlice. Leave String.prefix and labeled calls to lookup.
    private func prefixedArrayInput(_ id: NodeID) -> (array: NodeID, limit: NodeID)? {
        guard index.runtime, tree[id].kind == .invoke, tree.children(id).count == 2,
              let method = tree.children(id).first, tree[method].kind == .member,
              tree.text(method) == "prefix", let array = tree.children(method).first,
              let limit = tree.children(id).last, tree[limit].kind != .argument,
              tree[array].kind == .array || hint(array)?.isArray == true else { return nil }
        return (array, limit)
    }

    /// A nonescaping, single-expression closure is checked once in the
    /// caller's scopes. Bind the parameter to the borrowed payload or to
    /// the current element. No function object or capture box escapes.
    func transform(_ id: NodeID, _ expected: ValueType?, predicate bound: (source: Value, slot: Int, receiver: Value?)? = nil,
                   skippingFirst: Bool = false) throws -> Value {
        let parts = tree.children(id)
        let member = parts.first!, expression = parts.last!
        guard let base = tree.children(member).first else { throw error(id, "missing transform receiver") }
        if tree.text(member) == "max", tree[base].kind == .transform,
           let inner = tree.children(base).first, tree.text(inner) == "compactMap" {
            return try maximumPair(base, comparison: expression, at: id)
        }
        if tree[expression].kind == .typedClosure {
            guard tree.text(member) == "compactMap" else { throw error(expression, "expected typed compactMap") }
            return try guardedCompactMap(id, base: base, closure: expression)
        }
        let method = tree.text(member)
        let flat = method == "flatMap"
        let name = tree.text(id)
        if method == "map", let result = try rawCaseProjection(base, parameter: name, body: expression, at: id) {
            return result
        }
        let receiver: Value
        var skip = skippingFirst
        var prefixLimit: Value?
        if let bound {
            receiver = bound.source
        } else if ["contains", "allSatisfy", "first", "firstIndex", "lastIndex", "filter"].contains(method),
                  let prefix = prefixedArrayInput(base) {
            receiver = try expr(prefix.array)
            guard receiver.type.isArray else { throw error(prefix.array, "expected an array before prefix") }
            prefixLimit = try require(prefix.limit, .scalar(.nativeInt))
        } else if ["contains", "allSatisfy", "first", "firstIndex", "lastIndex"].contains(method),
                  let input = droppedArrayInput(base) {
            receiver = try expr(input)
            guard receiver.type == .splitParts || receiver.type.isArray else {
                throw error(input, "expected an array before dropFirst")
            }
            skip = true
        } else if method == "allSatisfy", tree[base].kind == .member,
                  tree.text(base) == "unicodeScalars", let text = tree.children(base).first,
                  tree[text].kind == .string || hint(text) == .string {
            // Use the same owned scalar snapshot as a for-in loop. Keep
            // the original expression out of the per-element closure.
            receiver = try materializeArray(base, at: id)
        } else {
            receiver = try expr(base)
        }
        let slices = receiver.type == .splitParts
        if slices && !["first", "firstIndex", "allSatisfy", "contains"].contains(method) {
            throw error(id, "unsupported Substring array transform")
        }
        let source = slices ? splitStrings(receiver) : receiver
        if method == "max", case .collection(let item, false) = source.type {
            return try maximumRecord(source, item: item, comparison: expression, at: id)
        }
        var mapResult = expected?.payload
        if method == "map", mapResult == nil, case .collection(_, false) = source.type,
           tree[expression].kind == .call, case .record(let target) = hint(expression) {
            mapResult = .collection(target, keyed: false)
        }
        if method == "reduce", parts.count == 3 {

            let seed = try expr(parts[parts.startIndex + 1], expected: expected?.payload)
            guard case .scalar(let scalar) = seed.type, scalar != .void else {
                throw error(id, "expected a scalar reduce accumulator")
            }
            // The accumulator is a fresh local even when the seed is a variable.
            let result = snapshot(seed)
            let position = zero(.scalar(.nativeInt))
            switch source.type {
            case .array(let element): arrayCall(element, .count, source)
            case .collection(_, false): cellCall(.countList, source)
            default: throw error(id, "expected an Array for reduce")
            }
            let count = self.scalar(.nativeInt)
            body.code += [.loop, .get(position.first), .get(count.first), .binary(.lt, .nativeInt), .test]
            let mark = temporaries.count
            let item: Value
            if case .array(let element) = source.type {
                arrayCall(element, .get, source, position)
                item = popArrayItem(element)
            } else if case .collection(let type, false) = source.type {
                item = try readCell(source, item: type, keyed: false, key: position, at: id)
            } else { throw error(id, "expected an Array for reduce") }
            scopes.append(["$0": Place(value: result, mutable: false), "$1": Place(value: item, mutable: false)])
            defer { scopes.removeLast() }
            let next = try require(expression, seed.type)
            copy(next, to: result.first)
            _ = endOperands(mark, preserving: .void)
            if case .array = source.type { manage(item, copy: false) }
            body.code += [.get(position.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                          .set(position.first), .repeatLoop]
            return result
        }
        var nodes = bound == nil ? [expression] : []
        var implicit = false
        while let node = nodes.popLast() {
            if tree[node].kind == .reference, tree.text(node) == "$0" { implicit = true }
            if tree[node].kind == .transform {
                // A nested closure introduces its own shorthand scope.
                nodes.append(tree.children(node).first!)
            } else { nodes.append(contentsOf: tree.children(node)) }
        }
        guard bound != nil || implicit == (name == "$0") else {
            throw error(id, "use one named closure parameter or a shorthand argument")
        }
        let mark = temporaries.count
        scopes.append([:])
        defer { scopes.removeLast() }
        switch source.type {
        case .inlineArray(let element):
            guard let predicate = ArrayPredicate(rawValue: method) else {
                throw error(id, "unsupported '\(method)' transform on \(source.type.name)")
            }
            return try inlinePredicate(id, predicate, source, element, base: base) { item in
                scopes[scopes.count - 1][name] = Place(value: item, mutable: false)
                return try require(expression, .bool)
            }
        case .string where method == "allSatisfy" && tree[expression].kind == .member &&
            tree.text(expression) == "isNumber" && tree.children(expression).first.map({
                tree[$0].kind == .reference && tree.text($0) == name
            }) == true:
            stringCall(.allNumbers, source)
            return scalar(.bool)
        case .string where method == "firstIndex" || method == "lastIndex",
             .substring where method == "firstIndex" || method == "lastIndex":
            // Respect the order of predicate evaluation. nextCharacter
            // returns the end of the match, previousCharacter its start.
            let backward = method == "lastIndex"
            let result = zero(.optional(.stringIndex))
            let offset: Value
            if backward {
                stringCall(.utf8Count, source)
                offset = scalar(.nativeInt)
            } else { offset = zero(.scalar(.nativeInt)) }
            let character = allocate(.character)
            scopes[scopes.count - 1][name] = Place(value: character, mutable: false)
            body.code.append(.loop)
            let start = backward ? offset : snapshot(offset)
            stringCall(backward ? .previousCharacter : .nextCharacter, source, offset)
            pop(offset)
            pop(character)
            body.code += [.get(offset.first), .literal(.nativeInt, 0), .binary(.ge, .nativeInt), .test]
            let predicate = try require(expression, .bool)
            _ = endOperands(mark, preserving: .void)
            manage(character, copy: false)
            body.code += [.get(predicate.first), .branch, .literal(.bool, 1), .set(result.first), .get(start.first)]
            if source.type == .substring { body.code += [.get(source.first + 2), .binary(.add, .nativeInt)] }
            body.code += [.set(result.first + 1), .breakLoop, .end, .repeatLoop]
            return result
        case .string, .substring, .characterArray, .characterSlice:
            guard ["allSatisfy", "contains", "prefix", "drop"].contains(method) else {
                throw error(id, "unsupported character sequence transform")
            }
            let slice = method == "prefix" || method == "drop"
            let count = slice ? zero(.scalar(.nativeInt)) : .void
            let all = method == "allSatisfy"
            body.code.append(.literal(.bool, all ? 1 : 0))
            let answer = scalar(.bool)
            let offset = zero(.scalar(.nativeInt))
            let character = allocate(.character)
            scopes[scopes.count - 1][name] = Place(value: character, mutable: false)
            body.code.append(.loop)
            stringCall(.nextCharacter, source, offset)
            pop(offset)
            pop(character)
            // End of input returns an empty, immortal String and -1.
            body.code += [.get(offset.first), .literal(.nativeInt, 0), .binary(.ge, .nativeInt), .test]
            let predicate = try require(expression, .bool)
            _ = endOperands(mark, preserving: .void)
            manage(character, copy: false)
            push(predicate)
            if all || slice { body.code.append(.not) }
            body.code += [.branch, .get(predicate.first), .set(answer.first), .breakLoop, .end]
            if slice {
                body.code += [.get(count.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt), .set(count.first), .repeatLoop]
                if method == "drop" { return try droppingCharacters(source, count: count, at: id) }
                stringCall(.prefix, source, count)
                let hasOrigin = source.type == .substring || source.type == .characterSlice
                body.code.append(hasOrigin ? .get(source.first + 2) : .literal(.nativeInt, 0))
                let result = allocate(source.type.characters ? .characterSlice : .substring)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            body.code.append(.repeatLoop)
            return answer
        case .optional(let payload) where method == "map" || flat:
            let input = Value(type: payload, first: source.first + 1, count: source.count - 1)
            scopes[scopes.count - 1][name] = Place(value: input, mutable: false)
            body.code += [.get(source.first), .branch]
            let context = flat ? expected : expected?.payload
            let value = try expr(expression, expected: context)
            guard value.type != .void, flat == (value.type != value.type.payload) else {
                throw error(id, flat ? "flatMap requires an optional result" : "expected a nonoptional map result")
            }
            return try finishOptional(value, mark: mark, at: id)
        case .collection(let item, false)
            where ["first", "firstIndex", "contains", "allSatisfy", "filter"].contains(method):
            let i = zero(.scalar(.nativeInt))
            cellCall(.countList, source)
            let count = scalar(.nativeInt)
            let output: Value
            switch method {
            case "first": output = zero(.optional(.record(item)))
            case "firstIndex": output = zero(.optional(.scalar(.nativeInt)))
            case "filter":
                output = allocate(source.type)
                collectionCall(.makeList, item: item)
                pop(output)
            default:
                body.code.append(.literal(.bool, method == "allSatisfy" ? 1 : 0))
                output = scalar(.bool)
            }
            body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
            let input = try readCell(source, item: item, keyed: false, key: i, at: id)
            scopes[scopes.count - 1][name] = Place(value: input, mutable: false)
            let predicate = try require(expression, .bool)
            // Retain the candidate until the branch decision. A successful
            // first transfers it to the result and skips the release below.
            let keep = method == "first" || method == "filter"
            _ = endOperands(keep && index.managed(input.type) ? mark + 1 : mark, preserving: .void)
            push(predicate)
            if method == "allSatisfy" { body.code.append(.not) }
            body.code.append(.branch)
            switch method {
            case "filter":
                try storeCell(output, key: nil, item: input, unique: false, at: id)
            case "first":
                body.code += [.literal(.bool, 1), .set(output.first)]
                copy(input, to: output.first + 1)
                body.code.append(.breakLoop)
            case "firstIndex":
                body.code += [.literal(.bool, 1), .set(output.first), .get(i.first),
                              .set(output.first + 1), .breakLoop]
            default:
                body.code += [.get(predicate.first), .set(output.first), .breakLoop]
            }
            body.code.append(.end)
            _ = endOperands(mark, preserving: .void)
            body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                          .set(i.first), .repeatLoop]
            return index.managed(output.type) ? try acceptOwned(output, at: id) : output
        case .collection(let item, false) where flat:
            guard case .collection(let target, false) = expected?.payload else {
                throw error(id, "expected a concrete array result for flatMap")
            }
            let output = allocate(.collection(target, keyed: false))
            collectionCall(.makeList, item: target)
            pop(output)
            try forEachElement(source, item: item, at: id) { input in
                self.scopes[self.scopes.count - 1][name] = Place(value: input, mutable: false)
                let group = try self.require(expression, output.type)
                try self.appendContents(group, to: output, item: target, at: id)
            }
            return try acceptOwned(output, at: id)
        case .collection(let item, false) where method == "compactMap" && expected?.payload.isNominalArray == true:
            guard case .collection(let target, false) = expected?.payload else { throw error(id, "expected a nominal array") }
            return try mapCollection(source, item: item, target: target, compact: true, at: id) { input in
                self.scopes[self.scopes.count - 1][name] = Place(value: input, mutable: false)
                return try self.require(expression, .optional(.record(target)))
            }
        case .collection(let item, false) where method == "compactMap":
            let i = zero(.scalar(.nativeInt))
            cellCall(.countList, source)
            let count = scalar(.nativeInt)
            let output = allocate(.array(.string))
            arrayCall(.string, .make, arraySeed(.string), i)
            pop(output)
            body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
            let input = try readCell(source, item: item, keyed: false, key: i, at: id)
            scopes[scopes.count - 1][name] = Place(value: input, mutable: false)
            let result = try require(expression, .optional(.string))
            body.code += [.get(result.first), .branch]
            arrayCall(.string, .append, output, Value(type: .string, first: result.first + 1, count: 2))
            pop(output)
            body.code.append(.end)
            _ = endOperands(mark, preserving: .void)
            body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                          .set(i.first), .repeatLoop]
            return try acceptOwned(output, at: id)
        case .collection(let item, false) where method == "map" && mapResult?.isNominalArray == true:
            guard case .collection(let target, false) = mapResult else { throw error(id, "expected a nominal array") }
            return try mapCollection(source, item: item, target: target, compact: false, at: id) { input in
                self.scopes[self.scopes.count - 1][name] = Place(value: input, mutable: false)
                return try self.require(expression, .record(target))
            }
        case .collection(let item, true) where method == "compactMapValues" || method == "mapValues":
            if method == "mapValues", case .collection(let target, true) = expected?.payload,
               let output = resolve(target), target != "String" {
                return try mapDictionary(source, item: item, target: target, compact: false, at: id) { value in
                    self.scopes[self.scopes.count - 1][name] = Place(value: value, mutable: false)
                    return try self.require(expression, output)
                }
            }
            guard index.stringMapAccess != nil else { throw error(id, "expected a String dictionary") }
            let compact = method == "compactMapValues"
            return try mapDictionary(source, item: item, target: "String", compact: compact, at: id) { value in
                self.scopes[self.scopes.count - 1][name] = Place(value: value, mutable: false)
                return try self.require(expression, compact ? .optional(.string) : .string)
            }
        case .collection(let item, let keyed) where method == "map" || (method == "first" && keyed && item == "String"):
            let i = zero(.scalar(.nativeInt))
            cellCall(keyed ? .countMap : .countList, source)
            let count = scalar(.nativeInt)
            let type: ValueType = item == "String" ? .string : .record(item)
            let pair = ValueType.tuple([TupleElement(label: "key", type: .string), TupleElement(label: "value", type: type)])
            let output: Value
            if method == "first" {
                output = zero(.optional(pair))
            } else {
                output = allocate(.array(.string))
                arrayCall(.string, .make, arraySeed(.string), count)
                pop(output)
            }
            // Snapshot the keys once in Dictionary iteration order.
            // source stays alive and immutable across the transformation.
            let keys: Value?
            if keyed {
                cellCall(.keys, source)
                let list = allocate(.array(.string))
                pop(list)
                keys = list
            } else { keys = nil }
            body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
            let input: Value
            if let keys {
                arrayCall(.string, .get, keys, i)
                let key = try arrayItem(.string, at: id)
                let value = try readCell(source, item: item, keyed: true, key: key, at: id)
                body.code += [.get(value.first), .not, .branch, .unreachable, .end]
                input = allocate(pair)
                // Both projections borrow from per-element temporaries.
                copy(key, to: input.first)
                copy(Value(type: type, first: value.first + 1, count: value.count - 1),
                     to: input.first + key.count)
            } else {
                input = try readCell(source, item: item, keyed: false, key: i, at: id)
            }
            scopes[scopes.count - 1][name] = Place(value: input, mutable: false)
            if method == "first" {
                let predicate = try require(expression, .bool)
                body.code += [.get(predicate.first), .branch, .literal(.bool, 1), .set(output.first)]
                // Retain both projections before the per-element owners
                // are released. A match exits after the same cleanup as a miss.
                initializeResult(Value(type: pair, first: output.first + 1, count: input.count), from: input)
                body.code.append(.end)
            } else {
                let text = try require(expression, .string)
                arrayCall(.string, .set, output, i, text)
                pop(output)
            }
            _ = endOperands(mark, preserving: .void)
            if method == "first" { body.code += [.get(output.first), .branch, .breakLoop, .end] }
            body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                          .set(i.first), .repeatLoop]
            if let keys { manage(keys, copy: false) }
            return try acceptOwned(output, at: id)
        case .array(let element) where ["map", "compactMap", "filter", "allSatisfy", "contains", "first", "firstIndex", "lastIndex"].contains(method):
            body.code.append(.literal(.nativeInt, skip ? 1 : 0))
            let i = scalar(.nativeInt)
            arrayCall(element, .count, source)
            let count = scalar(.nativeInt)
            if let limit = prefixLimit {
                body.code += [.get(limit.first), .literal(.nativeInt, 0), .binary(.lt, .nativeInt),
                              .branch, .unreachable, .end,
                              .get(limit.first), .get(count.first), .binary(.lt, .nativeInt),
                              .branch, .get(limit.first), .set(count.first), .end]
            }
            let reverse = method == "lastIndex"
            func beginLoop() -> Value {
                if reverse {
                    // Test the exclusive end before decrementing. This
                    // handles empty input and preserves ArraySlice indices.
                    body.code += [.get(count.first), .set(i.first), .loop,
                                  .get(i.first), .literal(.nativeInt, skip ? 1 : 0), .binary(.gt, .nativeInt), .test,
                                  .get(i.first), .literal(.nativeInt, 1), .binary(.wrapSub, .nativeInt), .set(i.first)]
                } else {
                    body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
                }
                let item: Value
                if slices { item = splitItem(receiver, i) }
                else {
                    arrayCall(element, .get, source, i)
                    item = popArrayItem(element)
                }
                scopes[scopes.count - 1][name] = Place(value: item, mutable: false)
                return item
            }

            let output: Value
            if method == "map", case .collection(let item, false) = expected?.payload,
               index.nativeUnions[item] != nil || index.listAccessors[item] != nil {
                output = allocate(.collection(item, keyed: false))
                collectionCall(.makeList, item: item)
                pop(output)
                let input = beginLoop()
                let value = try require(expression, .record(item))
                try storeCell(output, key: nil, item: value, unique: false, at: id)
                _ = endOperands(mark, preserving: .void)
                manage(input, copy: false)
            } else if method == "map" || method == "compactMap" {
                let compact = method == "compactMap"
                let start = body.code.count
                let input = beginLoop()
                let context: ValueType?
                if case .array(let result) = expected?.payload {
                    context = compact ? .optional(result.type) : result.type
                } else { context = nil }
                let value = try expr(expression, expected: context)
                guard compact == (value.type != value.type.payload),
                      let kind = ArrayElement.allCases.first(where: { $0.type == value.type.payload }) else {
                    throw error(expression, "unsupported array \(method) result")
                }
                // Allocate before the loop once we know the element type.
                let loop = Array(body.code[start...])
                body.code.removeLast(loop.count)
                output = allocate(.array(kind))
                arrayCall(kind, .make, arraySeed(kind), compact ? i : count)
                pop(output)
                body.code += loop
                if compact {
                    body.code += [.get(value.first), .branch]
                    let item = Value(type: value.type.payload, first: value.first + 1, count: value.count - 1)
                    arrayCall(kind, .append, output, item)
                    pop(output)
                    body.code.append(.end)
                } else {
                    arrayCall(kind, .set, output, i, value)
                    pop(output)
                }
                _ = endOperands(mark, preserving: .void)
                manage(input, copy: false)
            } else {
                if method == "filter" {
                    output = allocate(source.type)
                    arrayCall(element, .make, arraySeed(element), i)
                    pop(output)
                } else if method == "first" {
                    output = zero(.optional(slices ? .substring : element.type))
                } else if method == "firstIndex" || reverse {
                    output = zero(.optional(.scalar(.nativeInt)))
                } else {
                    // The initial answer is also the answer for an empty array.
                    body.code.append(.literal(.bool, method == "allSatisfy" ? 1 : 0))
                    output = scalar(.bool)
                }
                let item = beginLoop()
                let predicate: Value
                if let bound { predicate = try emitCall(bound.slot, bound.receiver, [item], at: id) }
                else { predicate = try require(expression, .bool) }
                // Dispose of per-element owned values on both exit paths.
                _ = endOperands(mark, preserving: .void)
                // Keep filter and first candidates alive until the decision.
                if method != "filter" && method != "first" { manage(item, copy: false) }
                push(predicate)
                if method == "allSatisfy" { body.code.append(.not) }
                body.code.append(.branch)
                if method == "filter" {
                    arrayCall(element, .append, output, item)
                    pop(output)
                } else if method == "first" {
                    // Move the +1 from Array.get into the payload. The break
                    // skips cleanup, which releases only rejected candidates.
                    body.code += [.literal(.bool, 1), .set(output.first)]
                    copy(item, to: output.first + 1)
                    body.code.append(.breakLoop)
                } else if method == "firstIndex" || reverse {
                    body.code += [.literal(.bool, 1), .set(output.first), .get(i.first), .set(output.first + 1), .breakLoop]
                } else {
                    body.code += [.get(predicate.first), .set(output.first), .breakLoop]
                }
                body.code.append(.end)
                if method == "filter" || method == "first" { manage(item, copy: false) }
            }
            if !reverse {
                body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt), .set(i.first)]
            }
            body.code.append(.repeatLoop)
            return index.managed(output.type) ? try acceptOwned(output, at: id) : output
        default: throw error(id, "unsupported '\(method)' transform on \(source.type.name)")
        }
    }
}

extension ValueChecker {
    // A local guard failure skips one element. Never emit a function
    // return or release the outer function's captures on that edge.
    private func guardedCompactMap(_ id: NodeID, base: NodeID, closure: NodeID) throws -> Value {
        let parts = tree.children(closure)
        guard let annotation = parts.first, let code = parts.last,
              case .optional(.record(let target)) = resolve(tree.text(annotation)),
              index.listAccessors[target] != nil else {
            throw error(closure, "expected a supported optional element type")
        }
        let statements = tree.children(code)
        guard statements.count == 2, let check = statements.first, tree[check].kind == .guardStmt,
              let failure = tree.children(check).last, tree.children(failure).count == 1,
              let skip = tree.children(failure).first, tree[skip].kind == .exit,
              let nothing = tree.children(skip).first, tree[nothing].kind == .reference, tree.text(nothing) == "nil",
              let exit = statements.last, tree[exit].kind == .exit, let result = tree.children(exit).first else {
            throw error(closure, "expected guard returning nil followed by a return")
        }
        let source = try expr(base)
        guard case .collection(let item, false) = source.type else { throw error(base, "expected a record array") }
        let output = allocate(.collection(target, keyed: false))
        collectionCall(.makeList, item: target)
        pop(output)
        try forEachElement(source, item: item, at: id) { input in
            let start = self.owners.count
            self.scopes.append([self.tree.text(id): Place(value: input, mutable: false)])
            let bindings = try self.conditions(self.tree.children(check).dropLast())
            self.body.code.append(.branch)
            self.scopes.append(bindings)
            let mark = self.temporaries.count
            let value = try self.require(result, .optional(.record(target)))
            self.body.code += [.get(value.first), .branch]
            let payload = Value(type: .record(target), first: value.first + 1, count: value.count - 1)
            try self.storeCell(output, key: nil, item: payload, unique: false, at: id)
            self.body.code.append(.end)
            _ = self.endOperands(mark, preserving: .void)
            self.body.code.append(.end)
            self.releaseOwners(from: start)
            self.owners.removeLast(self.owners.count - start)
            self.scopes.removeLast(2)
        }
        return try acceptOwned(output, at: id)
    }

    // A nested traversal must unwind only the current iteration. An
    // outer capture or group array may still be read by the next iteration.
    func forEachElement(_ source: Value, item: String, at id: NodeID,
                                visit: (Value) throws -> Void) throws {
        let i = zero(.scalar(.nativeInt))
        cellCall(.countList, source)
        let count = scalar(.nativeInt)
        body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
        let mark = temporaries.count
        try visit(readCell(source, item: item, keyed: false, key: i, at: id))
        _ = endOperands(mark, preserving: .void)
        body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                      .set(i.first), .repeatLoop]
    }

    func appendContents(_ source: Value, to output: Value, item: String, at id: NodeID) throws {
        try forEachElement(source, item: item, at: id) { value in
            try self.storeCell(output, key: nil, item: value, unique: false, at: id)
        }
    }

    func mapDictionary(_ source: Value, item: String, target: String, compact: Bool,
                       at id: NodeID, project: (Value) throws -> Value) throws -> Value {
        let output = allocate(.collection(target, keyed: true))
        collectionCall(.makeMap, item: target)
        pop(output)
        cellCall(.keys, source)
        let keys = allocate(.array(.string))
        pop(keys)
        let i = zero(.scalar(.nativeInt))
        arrayCall(.string, .count, keys)
        let count = scalar(.nativeInt)
        body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
        let mark = temporaries.count
        arrayCall(.string, .get, keys, i)
        let key = try arrayItem(.string, at: id)
        let value = try readCell(source, item: item, keyed: true, key: key, at: id)
        body.code += [.get(value.first), .not, .branch, .unreachable, .end]
        let result = try project(Value(type: value.type.payload, first: value.first + 1, count: value.count - 1))
        if compact {
            body.code += [.get(result.first), .branch]
            let payload = Value(type: result.type.payload, first: result.first + 1, count: result.count - 1)
            try storeCell(output, key: key, item: payload, unique: true, at: id)
            body.code.append(.end)
        } else {
            try storeCell(output, key: key, item: result, unique: true, at: id)
        }
        _ = endOperands(mark, preserving: .void)
        body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                      .set(i.first), .repeatLoop]
        manage(keys, copy: false)
        return try acceptOwned(output, at: id)
    }

    // Both arrays hold their concrete Swift element type. Each iteration
    // owns the subscript copy and the projected value until append copies it.
    func mapCollection(_ source: Value, item: String, target: String, compact: Bool,
                       at id: NodeID, project: (Value) throws -> Value) throws -> Value {
        let output = allocate(.collection(target, keyed: false))
        collectionCall(.makeList, item: target)
        pop(output)
        try forEachElement(source, item: item, at: id) { input in
            let value = try project(input)
            if compact {
                self.body.code += [.get(value.first), .branch]
                let payload = Value(type: value.type.payload, first: value.first + 1, count: value.count - 1)
                try self.storeCell(output, key: nil, item: payload, unique: false, at: id)
                self.body.code.append(.end)
            } else {
                try self.storeCell(output, key: nil, item: value, unique: false, at: id)
            }
        }
        return try acceptOwned(output, at: id)
    }
}

private extension ValueType {
    var isNominalArray: Bool {
        if case .collection(_, false) = self { return true }
        return false
    }
}
