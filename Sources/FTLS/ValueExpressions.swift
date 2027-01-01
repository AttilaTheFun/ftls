import FTLSCore

extension ValueChecker {
    func require(_ id: NodeID, _ type: ValueType) throws -> Value {
        try coerce(expr(id, expected: type), to: type, at: id)
    }

    private func coerce(_ value: Value, to type: ValueType, at id: NodeID) throws -> Value {
        if value.type == type { return value }
        // Adding or removing labels is positional when one tuple has no
        // labels. Two labeled tuples may require reordering instead.
        if case .tuple(let source) = value.type, case .tuple(let target) = type,
           source.allSatisfy({ $0.label == nil }) || target.allSatisfy({ $0.label == nil }),
           source.map(\.type) == target.map(\.type) {
            let renamed = Value(type: type, first: value.first, count: value.count)
            if consumeTemporary(value) { temporaries.append(renamed) }
            return renamed
        }
        if case .optional(let payload) = type, payload == value.type {
            let result = allocate(type)
            body.code += [.literal(.bool, 1), .set(result.first)]
            initializeResult(Value(type: payload, first: result.first + 1, count: value.count), from: value)
            return index.managed(payload) ? try acceptOwned(result, at: id) : result
        }
        throw error(id, "expected \(type.name), got \(value.type.name)")
    }

    /// Hints never execute code or search alternative constraint solutions.
    /// Unknowns are contextualized once at their use site.
    func hint(_ id: NodeID) -> ValueType? {
        let name = tree.text(id)
        let parts = tree.children(id)
        switch tree[id].kind {
        case .interpolation: return .string
        case .boolean: return .bool
        case .reference: return local(name)?.value.type
        case .prefix, .argument: return hint(parts.first!)
        case .member:
            if let value = boundProjections[id] { return value.type }
            guard let base = parts.first, let type = hint(base) else { return nil }
            if case .array(let element) = type, name == "first" || name == "last" { return .optional(element.type) }
            if type == .scalar(.unicode), name == "value" { return .scalar(.u32) }
            return visibleField(name, in: type)?.type ?? getter(name, owner: type, static: false).map { index.functions[$0].result }
        case .invoke:
            let member = parts.first!
            if tree[member].kind == .member, let base = tree.children(member).first,
               let module = moduleQualifier(base) {
                return index.imports.first { $0.module == module && $0.name == tree.text(member) }?.resultType
            }
            if tree[member].kind == .member, let base = tree.children(member).first,
               let (name, module) = importedMethod(base, name: tree.text(member)),
               let item = index.imports.first(where: {
                   $0.name == name && (module == nil || $0.module == module) && $0.visible(in: tree)
               }) { return item.resultType }
            if tree.text(member) == "squareRoot", let base = tree.children(member).first { return hint(base) }
            return nil
        case .subscriptCall:
            guard let type = hint(parts.first!) else { return nil }
            if case .collection(let item, let keyed) = type {
                if keyed, item.first == "[", let element = resolve(item) { return .optional(element) }
                if keyed && item == "String" { return .optional(.string) }
                return keyed ? .optional(.record(item)) : .record(item)
            }
            if type == .splitParts { return .substring }
            if case .inlineArray(let element) = type { return element }
            if case .array(let element) = type { return element.type }
            if case .vector(_, let s) = type { return .scalar(s) }
            let slots = index.overloads["subscript"]?.filter { index.functions[$0].owner == type }
            if let slots, slots.count == 1 { return index.functions[slots[0]].result }
            return nil
        case .call:
            if let type = resolve(name) {
                guard case .record = type else { return type }
                if index.stringRawValues[type] != nil, parts.count == 1,
                   let argument = parts.first, tree[argument].kind == .argument,
                   tree.text(argument) == "rawValue" { return .optional(type) }
                // Initializers can differ in failability. Only hint the
                // result when all possible constructors agree on it.
                let labels = parts.map { tree[$0].kind == .argument ? tree.text($0) : "_" }
                var result: ValueType? = index.layouts[type]?.memberwise == true ? type : nil
                for slot in index.overloads["init"] ?? [] {
                    let candidate = index.functions[slot]
                    guard candidate.owner == type, visible(candidate) else { continue }
                    var remaining = labels[...]
                    var matches = true
                    for parameter in candidate.parameters {
                        if remaining.first == parameter.label { remaining = remaining.dropFirst() }
                        else if parameter.defaultValue == nil { matches = false; break }
                    }
                    guard matches && remaining.isEmpty else { continue }
                    if let result, result != candidate.result { return nil }
                    result = candidate.result
                }
                return result
            }
            if let slots = index.overloads[name], slots.count == 1 { return index.functions[slots[0]].result }
            if let item = index.imports.first(where: { $0.name == name && $0.visible(in: tree) }) {
                return item.resultType
            }
            return nil
        case .binary:
            if Binary(rawValue: name)?.comparison == true || name == "&&" || name == "||" { return .bool }
            if name == "<<" || name == ">>" { return hint(parts.first!) }
            if name == "??" { return hint(parts.first!)?.payload ?? hint(parts.last!) }
            // A nominal operator may have a result unrelated to its operands.
            if index.overloads[name] != nil { return nil }
            return hint(parts.first!) ?? hint(parts.last!)
        default: return nil
        }
    }

    // Initialize every lane, including a nil optional's payload. Copy
    // forwarding, snapshot borrowing and packed register selection rely
    // on definite writes, including on every trip around a loop.
    func zero(_ type: ValueType) -> Value {
        let result = allocate(type)
        for i in result.slots { body.code += [.literal(body.locals[i], 0), .set(i)] }
        return result
    }

    func scalar(_ type: Scalar) -> Value {
        let result = allocate(.scalar(type))
        pop(result)
        return result
    }

    func literal(_ id: NodeID, _ context: ValueType?, negative: Bool = false) throws -> Value {
        let (type, bits) = try tree.literal(id, context?.payload.element, negative: negative, target: index.target)
        body.code.append(.literal(type, bits))
        return scalar(type)
    }

    func expr(_ id: NodeID, expected: ValueType? = nil) throws -> Value {
        let mark = temporaries.count
        let result = try evaluate(id, expected: expected)
        return endOperands(mark, preserving: result)
    }

    private func evaluate(_ id: NodeID, expected: ValueType?) throws -> Value {
        let name = tree.text(id)
        // Account for the additional argument, overload and projection
        // frames of nested calls on small debug worker stacks.
        let cost: Int
        switch tree[id].kind {
        case .invoke, .call, .subscriptCall, .transform: cost = 5
        case .conditional, .array, .selection, .optionalChain: cost = 2
        default: cost = 1
        }
        depth += cost
        defer { depth -= cost }
        guard depth <= 66 else { throw error(id, "value expression is too deeply nested") }
        switch tree[id].kind {
        case .chainInput:
            guard let chainInput else { throw error(id, "missing optional chain receiver") }
            return chainInput
        case .optionalChain: return try optionalChain(id, expected)
        case .transform: return try transform(id, expected)
        case .interpolation: return try interpolate(id)
        case .string:
            if index.runtime, expected?.payload == .character, Self.scalarLiteral(name) != nil {
                let storage = try inlineString(id)
                return Value(type: .character, first: storage.first, count: 2)
            }
            if index.runtime, expected == nil || expected?.payload == .string { return try inlineString(id) }
            guard expected?.payload == .scalar(.unicode), let codepoint = Self.scalarLiteral(name) else {
                throw error(id, "expected a single scalar literal in a Unicode.Scalar context")
            }
            body.code.append(.literal(.unicode, UInt64(codepoint.value)))
            return scalar(.unicode)
        case .integer where expected?.payload == .fixedInteger && name == "0":
            return try integerConstant(0, at: id)
        case .integer, .floating: return try literal(id, expected)
        case .boolean:
            body.code.append(.literal(.bool, name == "true" ? 1 : 0))
            return scalar(.bool)
        case .reference: return try referenceExpr(id, expected)
        case .member: return try memberExpr(id, expected)
        case .prefix: return try prefixExpr(id, expected)
        case .unwrap: return try unwrapExpr(id, expected)
        case .binary where name == "??": return try coalesce(id, expected)
        case .binary: return try binaryExpr(id, expected)
        case .call, .invoke, .subscriptCall: return try call(id, expected)
        case .tuple: return try tupleExpr(id, expected)
        case .dictionary, .array:
            if case .collection(let item, let keyed) = expected?.payload {
                return try collectionLiteral(id, item: item, keyed: keyed)
            }
            guard tree[id].kind == .array else { throw error(id, "expected a supported dictionary type") }
            return try arrayExpr(id, expected)
        case .conditional: return try conditionalExpr(id, expected)
        case .selection: return try selectionExpr(id, expected)
        case .tryExpr where info.function.isThrowing && !info.function.isAsync:
            guard !info.initializer else { throw error(id, "only the first String decode may throw in an enum initializer") }
            guard name.isEmpty, localName == nil, !inDefault, let inner = tree.children(id).first else {
                throw error(id, "unsupported try expression")
            }
            let previous = trying
            trying = true
            defer { trying = previous }
            return try expr(inner, expected: expected)
        default: throw error(id, "expected a value expression")
        }
    }

    private func classField(_ parent: Value, at id: NodeID) throws -> Value {
        let name = tree.text(id)
        guard case .object(let owner) = parent.type, let entry = index.classes[owner],
              let property = entry.fields[name] else {
            throw error(id, "unknown stored class property '\(name)'")
        }
        if let input = entry.item.fields.first(where: { $0.name == name })?.callbackInput {
            guard entry.local, index.wordRecords[input]?.stringPair == true, index.runtime else {
                throw error(id, "expected a local callback over a two-String record")
            }
            try checkIsolation(entry, reading: property, at: id)
            push(parent)
            body.code.append(.call(index.functions.count + property.getter))
            let value = allocate(.optional(.recordCallback(input)))
            body.code += [.set(value.first + 2), .set(value.first + 1),
                          .get(value.first + 1), .literal(.nativeUInt, 0), .binary(.ne, .nativeUInt), .set(value.first)]
            return try acceptOwned(value, at: id)
        }
        guard let field = resolve(property.type) else {
            throw error(id, "unknown stored class property '\(name)'")
        }
        if entry.item.privateFields?.contains(name) == true {
            guard entry.local, info.function.kind == .finalMethod, info.function.owner == owner else {
                throw error(id, "'\(name)' is private to '\(owner)'")
            }
        }
        if let name = entry.item.fields.first(where: { $0.name == name })?.optionalRecord {
            guard entry.local, field == .optional(.record(name)), property.type == name + "?",
                  index.wordRecords[name]?.stringPair == true else {
                throw error(id, "expected a local stored optional record")
            }
        }
        try checkIsolation(entry, reading: property, at: id)
        push(parent)
        body.code.append(.call(index.functions.count + property.getter))
        let result = allocate(field)
        pop(result)
        if index.managed(field) { return try acceptOwned(result, at: id) }
        return result
    }

    private func referenceExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let name = tree.text(id)
        if name == "oldValue", info.function.name == "didSet.body" {
            throw error(id, "oldValue is unsupported in didSet")
        }
        if name == "nil", let expected, case .optional = expected { return zero(expected) }
        if info.function.kind == .deinitializer, name == "self" {
            throw error(id, "only stored property access on self is supported during deinit")
        }
        if let value = local(name) { return try read(value, at: id) }
        if let receiver,
           index.classes[info.function.owner]?.fields[name] != nil {
            return try classField(read(receiver, at: id), at: id)
        }
        if info.function.kind == .typeGetter || info.function.kind == .typeMethod, let owner = info.owner,
           let slot = getter(name, owner: owner, static: true) {
            return try emitCall(slot, nil, [], at: id)
        }
        if let receiver, let storage = presenceStorage(name, on: receiver.value) {
            try checkRead(receiver.value, at: id)
            body.code += [.get(storage.first), .get(storage.first + 1), .binary(.bitAnd, .bool)]
            return scalar(.bool)
        }
        if name == "rawValue", let receiver, index.stringRawValues[receiver.value.type] != nil {
            return try rawValue(read(receiver, at: id), at: id)
        }
        if let receiver, let slot = getter(name, owner: receiver.value.type, static: false) {
            return try emitCall(slot, try read(receiver, at: id), [], at: id)
        }
        if localFunctions[name] != nil { throw error(id, "escaping local functions are unsupported") }
        if let receiver, receiver.value.type == .string, name == "count" || name == "isEmpty" {
            return stringProperty(name, try read(receiver, at: id))
        }
        throw error(id, "unknown local '\(name)'")
    }

    private func stringProperty(_ name: String, _ value: Value) -> Value {
        let count = name == "count"
        stringCall(count ? .count : .isEmpty, value)
        return scalar(count ? .nativeInt : .bool)
    }

    private func memberExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        if let value = boundProjections[id] { return value }
        let name = tree.text(id)
        let parts = tree.children(id)
        let first = parts.first
        if info.function.kind == .deinitializer, let first, tree[first].kind == .reference,
           tree.text(first) == "self", let receiver {
            return try classField(read(receiver, at: first), at: id)
        }
        if let location = place(id) { return try read(location, at: id) }
        if index.runtime, tree.importsFoundation, name == "alphanumerics", let first,
           tree[first].kind == .reference, tree.text(first) == "CharacterSet", local("CharacterSet") == nil,
           resolve("CharacterSet") == nil {
            let storage = smallString("".utf8)
            return Value(type: .allowedCharacters, first: storage.first, count: 2)
        }
        let type = first.map { staticBase($0) } ?? expected?.payload
        if let type {
            if let field = index.textForwards.first(where: { $0.item.enumOwner == type.name && $0.item.name == name }) {
                guard inMainActorMethod else { throw error(id, "property access requires a @MainActor context") }
                body.code.append(.call(index.functions.count + field.getter))
                let result = allocate(.optional(.string))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if case .object(let owner) = type, let entry = index.classes[owner],
               let getter = entry.instances[name] {
                try checkIsolation(entry, at: id)
                let offset = index.functions.count
                body.code += [.literal(.nativeUInt, 0), .call(offset + entry.metadata), .call(offset + getter)]
                let result = allocate(type)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if let tag = index.cases[type]?.firstIndex(of: name) {
                guard index.payloads[type]?[tag] == nil else { throw error(id, "missing associated value") }
                let result = index.payloads[type] == nil ? allocate(type) : zero(type)
                body.code += [.literal(.i32, UInt64(tag)), .set(result.first)]
                return result
            }
            if type == .fixedInteger, name == "min" || name == "max" {
                return try integerConstant(name == "min" ? 1 : 2, at: id)
            }
            if name == "zero", case .vector = type { return zero(type) }
            if let slot = getter(name, owner: type, static: true) {
                return try emitCall(slot, nil, [], at: id)
            }
            throw error(id, "unknown static property '\(name)' on \(type.name)")
        }
        guard let first else { throw error(id, "member requires a type context") }
        if let property = try importedProperty(first, name: name, at: id) { return property }
        if name == "last", tree[first].kind == .invoke, tree.children(first).count == 2,
           let method = tree.children(first).first, tree.text(method) == "ranges",
           let receiver = tree.children(method).first, let label = tree.children(first).last,
           tree[label].kind == .argument, tree.text(label) == "of", let key = tree.children(label).first {
            let text = try require(receiver, .substring)
            stringCall(.lastRange, text, try require(key, .string))
            let result = allocate(.optional(.stringRange))
            pop(result)
            for i in 1...2 {
                body.code += [.get(result.first + i), .get(text.first + 2), .binary(.add, .nativeInt), .set(result.first + i)]
            }
            return result
        }
        if name == "first", let (text, separator) = try splitOperands(first) {
            stringCall(.splitSlice, text, separator)
            let result = allocate(.optional(.substring))
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if index.runtime, name == "count", tree[first].kind == .member, tree.text(first) == "utf8",
           let base = tree.children(first).first, hint(base).map({ $0 == .string || $0 == .substring }) ?? true {
            let text = try scalarReceiver(base, allowString: true)
            guard text.type == .string || text.type == .substring else { throw error(base, "expected String or Substring") }
            stringCall(.utf8Count, text)
            return scalar(.nativeInt)
        }
        if name == "count", let input = setSequence(first) {
            let sequence = try expr(input)
            guard case .array(let element) = sequence.type else {
                throw error(input, "expected an array for Set construction")
            }
            arrayCall(element, .distinctCount, sequence)
            return scalar(.nativeInt)
        }
        if name == "count", let (text, separator) = try splitOperands(first) {
            stringCall(.splitCount, text, separator)
            return scalar(.nativeInt)
        }
        let value = try (name == "count" || name == "isEmpty") ? scalarReceiver(first, allowString: true) : expr(first)
        if value.type == .stringSet, name == "count" || name == "isEmpty" {
            stringCall(.setCount, value)
            if name == "count" { return scalar(.nativeInt) }
            body.code += [.literal(.nativeInt, 0), .binary(.eq, .nativeInt)]
            return scalar(.bool)
        }
        if case .object = value.type { return try classField(value, at: id) }
        if name == "removingPercentEncoding", value.type == .string, tree.importsFoundation {
            stringCall(.percentDecode, value)
            let result = allocate(.optional(.string))
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if name == "timeIntervalSince1970", value.type == .date, tree.importsFoundation, let slot = index.dateInterval {
            push(value)
            body.code.append(.call(index.functions.count + slot))
            return scalar(.f64)
        }
        if case .tuple(let elements) = value.type {
            var start = value.first
            for (i, element) in elements.enumerated() {
                let count = index.lanes(element.type).count
                if name == element.label || name == String(i) {
                    return Value(type: element.type, first: start, count: count)
                }
                start += count
            }
        }
        if let field = visibleField(name, in: value.type) { return project(value, field) }
        if name == "rawValue", index.stringRawValues[value.type] != nil {
            return try rawValue(value, at: id)
        }
        let array = value.type == .splitParts ? splitStrings(value) : value
        if case .array(let element) = array.type, name == "first" || name == "last" {
            arrayCall(element, .count, array)
            let count = scalar(.nativeInt)
            body.code += [.get(count.first), .literal(.nativeInt, 0), .binary(.ne, .nativeInt), .branch]
            let mark = temporaries.count
            let position: Value
            if name == "first" { position = zero(.scalar(.nativeInt)) }
            else {
                body.code += [.get(count.first), .literal(.nativeInt, 1), .binary(.sub, .nativeInt)]
                position = scalar(.nativeInt)
            }
            if value.type == .splitParts {
                let item = try acceptOwned(splitItem(value, position), at: id)
                return try finishOptional(item, mark: mark, at: id)
            }
            arrayCall(element, .get, value, position)
            let item = try arrayItem(element, at: id)
            return try finishOptional(item, mark: mark, at: id)
        }
        if case .collection(_, let keyed) = value.type, name == "count" || name == "isEmpty" {
            cellCall(keyed ? .countMap : .countList, value)
            if name == "count" { return scalar(.nativeInt) }
            body.code += [.literal(.nativeInt, 0), .binary(.eq, .nativeInt)]
            return scalar(.bool)
        }
        if case .inlineArray = value.type, name == "count" || name == "isEmpty" {
            body.code.append(.get(value.first))
            if name == "count" { return scalar(index.integer) }
            body.code += [.literal(index.integer, 0), .binary(.eq, index.integer)]
            return scalar(.bool)
        }
        if case .array(let element) = array.type, name == "count" || name == "isEmpty" {
            arrayCall(element, .count, array)
            if name == "count" { return scalar(.nativeInt) }
            body.code += [.literal(.nativeInt, 0), .binary(.eq, .nativeInt)]
            return scalar(.bool)
        }
        if value.type == .string, name == "startIndex" { return zero(.stringIndex) }
        if value.type == .substring, name == "startIndex" || name == "endIndex" {
            let result = allocate(.stringIndex)
            body.code.append(.get(value.first + 2))
            if name == "endIndex" {
                stringCall(.utf8Count, value)
                body.code.append(.binary(.add, .nativeInt))
            }
            pop(result)
            return result
        }
        if value.type.characters, name == "startIndex" || name == "endIndex" {
            if value.type == .characterSlice { body.code.append(.get(value.first + 2)) }
            else { body.code.append(.literal(.nativeInt, 0)) }
            if name == "endIndex" {
                stringCall(.count, value)
                body.code.append(.binary(.add, .nativeInt))
            }
            return scalar(.nativeInt)
        }
        if value.type == .string || value.type == .substring || value.type.characters, name == "first" || name == "last" {
            stringCall(name == "first" ? .firstCharacter : .lastCharacter, value)
            let result = allocate(.optional(.character))
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if value.type == .character, let op = StringOperation(rawValue: name), [.isASCII, .isLetter, .isNumber].contains(op) {
            stringCall(op, value)
            return scalar(.bool)
        }
        if value.type == .character, name == "isWhitespace" || name == "isNewline" {
            stringCall(name == "isWhitespace" ? .whitespace : .newline, value)
            return scalar(.bool)
        }
        if value.type == .string || value.type == .substring || value.type.characters, name == "count" || name == "isEmpty" {
            if value.type == .string, let slot = getter(name, owner: .string, static: false) {
                return try emitCall(slot, value, [], at: id)
            }
            return stringProperty(name, value)
        }
        if value.type == .scalar(.unicode), name == "value" {
            push(value)
            return scalar(.u32)
        }
        if name == "isNaN", value.type == .scalar(.f64) {
            push(value)
            push(value)
            body.code.append(.binary(.ne, .f64))
            return scalar(.bool)
        }
        if name == "isFinite", case .scalar(let s) = value.type, s.floating {
            push(value)
            push(value)
            body.code += [.binary(.sub, s), .literal(s, 0), .binary(.eq, s)]
            return scalar(.bool)
        }
        if let slot = getter(name, owner: value.type, static: false) {
            return try emitCall(slot, value, [], at: id)
        }
        if value.type == .substring, let slot = getter(name, owner: .string, static: false),
           index.functions[slot].function.owner == "StringProtocol" {
            return try emitCall(slot, Value(type: .string, first: value.first, count: 2), [], at: id)
        }
        throw error(id, "unknown member '\(name)' on \(value.type.name)")
    }

    private func prefixExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let name = tree.text(id)
        let parts = tree.children(id)
        let first = parts.first
        let child = first!
        if name == "!" {
            push(try require(child, .bool))
            body.code.append(.not)
            return scalar(.bool)
        }
        if name == "~" {
            let value = try expr(child, expected: expected)
            guard case .scalar(let s) = value.type, s.integer else { throw error(id, "expected a scalar integer") }
            let ones = s.signed ? UInt64.max : UInt64.max >> (64 - s.bits)
            body.code += [.get(value.first), .literal(s, ones), .binary(.bitXor, s)]
            return scalar(s)
        }
        guard name == "-" else { throw error(id, "unsupported prefix operator") }
        if tree[child].kind == .integer || tree[child].kind == .floating {
            return try literal(child, expected, negative: true)
        }
        let value = try expr(child, expected: expected)
        guard let element = value.type.element, element.signed || element.floating else {
            throw error(id, "cannot negate \(value.type.name)")
        }
        let result = allocate(value.type)
        for i in 0..<result.count {
            body.code += [.get(value.first + i), .negate(element), .set(result.first + i)]
        }
        return result
    }

    private func optionalChain(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let parts = tree.children(id)
        let base = parts.first!, suffix = parts.last!
        if tree[suffix].kind == .invoke, let input = tree.children(suffix).first, tree[input].kind == .chainInput {
            guard discardedExpression == id, tree.children(suffix).count == 1,
                  localName == nil, !inDefault, info.function.kind != .deinitializer else {
                throw error(id, "expected a standalone optional callback with no arguments")
            }
            let parent: Value
            let name = tree.text(base)
            if tree[base].kind == .reference, local(name) == nil, localFunctions[name] == nil, let receiver {
                parent = try read(receiver, at: base)
            } else if tree[base].kind == .member, let value = tree.children(base).first {
                parent = try expr(value)
            } else {
                throw error(base, "expected a stored optional class callback")
            }
            guard case .object(let owner) = parent.type, let entry = index.classes[owner],
                  let field = entry.fields[name], field.type == "(() -> Void)?" else {
                throw error(base, "expected a stored optional class callback")
            }
            try checkIsolation(entry, reading: field, at: base)
            push(parent)
            body.code.append(.call(index.functions.count + field.getter))
            body.code.append(.optionalCallback(release: index.functions.count + index.releaseObject))
            return .void
        }
        let source = try expr(base)
        guard case .optional(let payload) = source.type else {
            throw error(id, "optional chaining requires an optional receiver")
        }
        let previous = chainInput
        defer { chainInput = previous }
        chainInput = Value(type: payload, first: source.first + 1, count: source.count - 1)
        let mark = temporaries.count
        body.code += [.get(source.first), .branch]
        let value = try expr(parts.last!, expected: expected?.payload)
        return try finishOptional(value, mark: mark, at: id)
    }

    private func unwrapExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let parts = tree.children(id)
        let first = parts.first
        let value = try expr(first!)
        guard case .optional(let type) = value.type else { throw error(id, "expected an optional") }
        body.code += [.get(value.first), .not, .branch, .unreachable, .end]
        return Value(type: type, first: value.first + 1, count: value.count - 1)
    }

    private func coalesce(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let parts = tree.children(id)
        let lhs = parts.first!, rhs = parts.last!
        let context = expected?.payload ?? hint(rhs)?.payload
        let left = try expr(lhs, expected: context.map(ValueType.optional))
        guard case .optional(let payload) = left.type else { throw error(id, "expected an optional") }
        // Emit the nil path first. A search or other transform may have
        // no type hint, so use the checked fallback to select T or T?.
        body.code += [.get(left.first), .not, .branch]
        let mark = temporaries.count
        let optional = expected == left.type || (expected == nil && (hint(rhs) == left.type || tree.text(rhs) == "nil"))
        let fallback = try expr(rhs, expected: optional ? left.type : payload)
        let keepTag = optional || (expected == nil && fallback.type == left.type)
        let result = allocate(keepTag ? left.type : payload)
        initializeResult(result, from: try coerce(fallback, to: result.type, at: rhs))
        _ = endOperands(mark, preserving: .void)
        body.code.append(.alternate)
        let present = Value(type: payload, first: left.first + 1, count: left.count - 1)
        initializeResult(result, from: keepTag ? left : present)
        body.code.append(.end)
        return index.managed(result.type) ? try acceptOwned(result, at: id) : result
    }

    private func binaryExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let name = tree.text(id)
        let parts = tree.children(id)
        let first = parts.first
        let lhs = first!, rhs = parts.last!
        if name == "&&" || name == "||" {
            push(try require(lhs, .bool))
            body.code.append(.booleanBranch)
            if name == "&&" { push(try require(rhs, .bool)) }
            else { body.code.append(.literal(.bool, 1)) }
            body.code.append(.alternate)
            if name == "||" { push(try require(rhs, .bool)) }
            else { body.code.append(.literal(.bool, 0)) }
            body.code.append(.end)
            return scalar(.bool)
        }
        if (name == "==" || name == "!=") && (tree.text(lhs) == "nil" || tree.text(rhs) == "nil") {
            let value = try expr(tree.text(lhs) == "nil" ? rhs : lhs)
            guard case .optional = value.type else { throw error(id, "nil comparison requires an optional") }
            body.code.append(.get(value.first))
            if name == "==" { body.code.append(.not) }
            return scalar(.bool)
        }
        if name == "<<" || name == ">>" {
            let value = try expr(lhs, expected: expected)
            return try shift(name == "<<", value, by: rhs, at: id)
        }
        let comparison = Binary(rawValue: name)?.comparison == true
        let context = comparison ? nil : expected
        let left = try expr(lhs, expected: hint(rhs) ?? context)
        if left.type == .substring, tree[rhs].kind == .string, name == "==" || name == "!=" {
            let text = Value(type: .string, first: left.first, count: 2)
            return try binary(name, text, require(rhs, .string), at: id)
        }
        let right: Value
        if name == "+", left.type == .string, tree[rhs].kind == .invoke,
           let method = tree.children(rhs).first, tree.text(method) == "dropFirst" {
            right = try stringConversion(rhs, at: id)
        } else { right = try expr(rhs, expected: left.type) }
        if (name == "==" || name == "!="), left.type != right.type, index.overloads[name] == nil {
            if case .optional(let wrapped) = left.type, wrapped == right.type {
                return try binary(name, left, coerce(right, to: left.type, at: rhs), at: id)
            }
            if case .optional(let wrapped) = right.type, wrapped == left.type {
                return try binary(name, coerce(left, to: right.type, at: lhs), right, at: id)
            }
        }
        return try binary(name, left, right, at: id)
    }

    private func tupleExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        guard let type = expected?.payload, case .tuple(let elements) = type,
              elements.count == tree.children(id).count else {
            throw error(id, "tuple requires matching context")
        }
        let result = allocate(type)
        var first = result.first
        for (element, child) in zip(elements, tree.children(id)) {
            let value = try require(child, element.type)
            initializeResult(Value(type: value.type, first: first, count: value.count), from: value)
            first += value.count
        }
        return index.managed(type) ? try acceptOwned(result, at: id) : result
    }

    private func arrayExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let parts = tree.children(id)
        if case .inlineArray(let element) = expected?.payload {
            return try inlineLiteral(id, element)
        }
        if index.standalone, expected == nil, let first = parts.first, configuration.typeChecking != .explicit {
            let type = hint(first) ?? .scalar(index.integer)
            if case .inlineArray(let element) = resolve("[\(type.name)]") {
                return try inlineLiteral(id, element)
            }
        }
        if case .array(let element) = expected?.payload { return try arrayLiteral(id, element) }
        if index.runtime, expected == nil, !parts.isEmpty, configuration.typeChecking != .explicit {
            let fallback: ValueType = tree[parts.first!].kind == .string ? .string : .scalar(.nativeInt)
            let inferred = parts.lazy.compactMap { self.hint($0) }.first ?? fallback
            if case .record(let item) = inferred, case .collection = resolve("[" + item + "]") {
                return try collectionLiteral(id, item: item, keyed: false)
            }
            if let element = ArrayElement.allCases.first(where: { $0.type == inferred }) {
                return try arrayLiteral(id, element)
            }
        }
        guard let type = expected?.payload, case .vector(let count, let s) = type,
              count == parts.count else { throw error(id, "expected a matching SIMD literal context") }
        let result = allocate(type)
        for (i, child) in parts.enumerated() {
            copy(try require(child, .scalar(s)), to: result.first + i)
        }
        return result
    }

    private func conditionalExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        let parts = tree.children(id)
        let first = parts.first
        push(try require(first!, .bool))
        body.code.append(.branch)
        let thenNode = parts[parts.startIndex + 1]
        let mark = temporaries.count
        let yes: Value
        if expected == nil, tree[thenNode].kind == .reference, tree.text(thenNode) == "nil",
           let other = hint(parts.last!), other != .void {
            yes = zero(.optional(other.payload))
        } else if let expected, case .optional = expected {
            // Promote the first arm before choosing the join type so
            // both "flag ? n : nil" and "flag ? nil : n" can typecheck.
            yes = try require(thenNode, expected)
        } else {
            let firstValue = try expr(thenNode, expected: expected)
            var tail = parts.last!
            while tree[tail].kind == .conditional { tail = tree.children(tail).last! }
            if expected == nil, firstValue.type != .void, firstValue.type.payload == firstValue.type,
               (tree[tail].kind == .reference && tree.text(tail) == "nil") || hint(tail) == .optional(firstValue.type) {
                yes = try coerce(firstValue, to: .optional(firstValue.type), at: thenNode)
            } else { yes = firstValue }
        }
        let result = allocate(yes.type)
        initializeResult(result, from: yes)
        _ = endOperands(mark, preserving: .void)
        body.code.append(.alternate)
        initializeResult(result, from: try require(parts.last!, result.type))
        _ = endOperands(mark, preserving: .void)
        body.code.append(.end)
        return index.managed(result.type) ? try acceptOwned(result, at: id) : result
    }

    private func selectionExpr(_ id: NodeID, _ expected: ValueType?) throws -> Value {
        var destination = expected.map(allocate)
        _ = try lowerSwitch(id) { node in
            let mark = temporaries.count
            if let destination {
                initializeResult(destination, from: try require(node, destination.type))
            } else {
                // Infer once from the first arm. Each subsequent arm must
                // produce that type without probing or re-emitting its body.
                guard configuration.typeChecking != .explicit else { throw error(id, "switch requires a result type") }
                let first = try expr(node)
                guard first.type != .void else { throw error(node, "expected a switch result") }
                let result = allocate(first.type)
                initializeResult(result, from: first)
                destination = result
            }
            _ = endOperands(mark, preserving: .void)
            return false
        }
        guard let result = destination else { throw error(id, "expected a switch arm") }
        return index.managed(result.type) ? try acceptOwned(result, at: id) : result
    }

    /// Leave a Bool on the evaluation stack. A containing type's synthesized
    /// equality must call the equality witness for each field, in order.
    private func equal(_ a: Value, _ b: Value, at id: NodeID) throws {
        depth += 1
        defer { depth -= 1 }
        guard depth <= 66 else { throw error(id, "equality is too deeply nested") }
        let type = a.type
        if let slots = index.overloads["=="] {
            let matches = slots.filter {
                let fn = index.functions[$0]
                return fn.result == .bool && fn.parameters.map(\.type) == [type, type]
            }
            if matches.count > 1 { throw error(id, "ambiguous equality witness") }
            if let slot = matches.first {
                push(try emitCall(slot, nil, [a, b], at: id))
                return
            }
        }
        switch type {
        case .recordCallback: throw error(id, "callback values do not conform to Equatable")
        case .object: throw error(id, "class equality requires a supported Equatable conformance")
        case .collection(let item, let keyed):
            let custom = index.overloads["=="]?.contains {
                index.functions[$0].parameters.map(\.type) == [.record(item), .record(item)]
            } ?? false
            guard !custom, index.layouts[.record(item)]?.equatable == true else {
                throw error(id, "collection equality requires synthesized Equatable elements")
            }
            cellCall(keyed ? .equalMap : .equalList, a, b)
        case .array(let element): arrayCall(element, .equal, a, b)
        case .stringSet: stringCall(.setEqual, a, b)
        case .string: stringCall(.equal, a, b)
        case .substring, .characterSlice, .characterArray:
            // String equality ignores the slice's starting index.
            stringCall(.equal, Value(type: .string, first: a.first, count: 2),
                       Value(type: .string, first: b.first, count: 2))
        case .inlineArray: throw error(id, "inline array equality is unsupported")
        case .tuple: throw error(id, "tuple equality is unsupported")
        case .record:
            if index.cases[type] != nil {
                guard index.layouts[type]?.equatable == true else { throw error(id, "expected an Equatable enum") }
                body.code += [.get(a.first), .get(b.first), .binary(.eq, .i32)]
                if let groups = index.layouts[type]?.payloadGroups, !groups.isEmpty {
                    // Different tags compare false without touching a payload.
                    // A matching tag with no associated value compares true.
                    body.code.append(.booleanBranch)
                    var pending = 0
                    for (field, tags) in groups {
                        testTags(tags, of: a)
                        body.code.append(.booleanBranch)
                        try equal(project(a, field), project(b, field), at: id)
                        body.code.append(.alternate)
                        pending += 1
                    }
                    body.code.append(.literal(.bool, 1))
                    for _ in 0..<pending { body.code.append(.end) }
                    body.code += [.alternate, .literal(.bool, 0), .end]
                }
                return
            }
            guard let layout = index.layouts[type], layout.equatable else {
                throw error(id, "expected Equatable operands")
            }
            for (i, field) in layout.fields.enumerated() {
                if i > 0 { body.code.append(.booleanBranch) }
                try equal(project(a, field), project(b, field), at: id)
                if i > 0 { body.code += [.alternate, .literal(.bool, 0), .end] }
            }
        case .optional(let payload):
            if case .record = payload, index.layouts[payload]?.equatable != true {
                throw error(id, "optional comparison requires an Equatable payload")
            }
            // Compare tags first. Neither a missing payload nor the values
            // of unselected fields may trigger a user-defined operator.
            body.code += [.get(a.first), .booleanBranch, .get(b.first), .booleanBranch]
            let x = Value(type: payload, first: a.first + 1, count: a.count - 1)
            let y = Value(type: payload, first: b.first + 1, count: b.count - 1)
            try equal(x, y, at: id)
            body.code += [.alternate, .literal(.bool, 0), .end, .alternate, .get(b.first), .not, .end]
        case .scalar, .vector:
            guard a.count > 0 else { throw error(id, "cannot compare Void") }
            for i in 0..<a.count {
                if i > 0 { body.code.append(.booleanBranch) }
                let lane = a.first + i
                body.code += [.get(lane), .get(b.first + i), .binary(.eq, body.locals[lane])]
                if i > 0 { body.code += [.alternate, .literal(.bool, 0), .end] }
            }
        }
    }

    func binary(_ name: String, _ lhs: Value, _ rhs: Value, at id: NodeID) throws -> Value {
        if let slots = index.overloads[name] {
            let matches = slots.filter { slot in
                let f = index.functions[slot]
                return f.parameters.count == 2 && f.parameters[0].type == lhs.type && f.parameters[1].type == rhs.type
            }
            if matches.count > 1 { throw error(id, "ambiguous operator '\(name)'") }
            if let slot = matches.first { return try emitCall(slot, nil, [lhs, rhs], at: id) }
        }
        guard let op = Binary(rawValue: name) else { throw error(id, "unknown operator '\(name)'") }
        if op == .shl || op == .shr { return try shift(op == .shl, lhs, by: rhs, at: id) }
        if op.comparison, lhs.type == .date, rhs.type == .date {
            push(lhs)
            push(rhs)
            body.code.append(.binary(op, .f64))
            return scalar(.bool)
        }
        if op == .eq || op == .ne,
           (lhs.type == .string && rhs.type == .substring) || (lhs.type == .substring && rhs.type == .string) {
            stringCall(.equal, lhs, rhs)
            if op == .ne { body.code.append(.not) }
            return scalar(.bool)
        }
        if lhs.type == rhs.type && (op == .eq || op == .ne) {
            if op == .ne, case .record = lhs.type, index.layouts[lhs.type]?.equatable != true {
                throw error(id, "expected Equatable operands")
            }
            try equal(lhs, rhs, at: id)
            if op == .ne { body.code.append(.not) }
            return scalar(.bool)
        }
        if case .collection(let item, false) = lhs.type, lhs.type == rhs.type, op == .add {
            let result = ownedCopy(lhs)
            try appendContents(rhs, to: result, item: item, at: id)
            return try acceptOwned(result, at: id)
        }
        if case .array(let element) = lhs.type, lhs.type == rhs.type, op == .add {
            arrayCall(element, .concat, lhs, rhs)
            let result = allocate(lhs.type)
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if lhs.type == .string, rhs.type == .string, op == .add {
            stringCall(.concat, lhs, rhs)
            let result = allocate(.string)
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if lhs.type == .string, rhs.type == .string, op.comparison {
            let invert = op == .ge || op == .le
            if op == .lt || op == .ge { stringCall(.less, lhs, rhs) }
            else { stringCall(.less, rhs, lhs) }
            if invert { body.code.append(.not) }
            return scalar(.bool)
        }
        guard let s = lhs.type.element, s == rhs.type.element, s.floating || s.integer || s == .unicode,
              s.integer || op.comparison || (s.floating && [.add, .sub, .mul, .div].contains(op)) else {
            throw error(id, "cannot apply '\(name)' to \(lhs.type.name) and \(rhs.type.name)")
        }
        if max(lhs.count, rhs.count) > 1 {
            guard !op.comparison, lhs.count == 1 || rhs.count == 1 || lhs.count == rhs.count,
                  s.floating || [.wrapAdd, .wrapSub, .wrapMul, .div, .rem].contains(op) else {
                throw error(id, "unavailable SIMD operation '\(name)'")
            }
        }
        let type = lhs.count > rhs.count ? lhs.type : rhs.type
        let result = allocate(op.comparison ? .bool : type)
        for i in 0..<result.count {
            body.code.append(.get(lhs.first + (lhs.count == 1 ? 0 : i)))
            body.code.append(.get(rhs.first + (rhs.count == 1 ? 0 : i)))
            body.emit(op, s, optimize: configuration.optimize)
            body.code.append(.set(result.first + i))
        }
        return result
    }
}

private extension ImportedFunction {
    var resultType: ValueType {
        if signature.nullableResult { return .optional(collectionResult ?? .string) }
        if signature.swiftString { return .string }
        if let collectionResult { return collectionResult }
        if signature.swiftOptional { return .optional(.scalar(signature.moreResults[0])) }
        return .scalar(signature.result)
    }
}
