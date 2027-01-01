import FTLSCore

private struct Argument {
    let label: String
    let value: NodeID
}

extension ValueChecker {
    func staticBase(_ id: NodeID) -> ValueType? {
        if tree[id].kind == .member, let base = tree.children(id).first, let owner = staticBase(base) {
            return resolve(owner.name + "." + tree.text(id))
        }
        guard tree[id].kind == .reference, local(tree.text(id)) == nil else { return nil }
        return resolve(tree.text(id))
    }

    // A qualified function value selects static methods on that exact
    // type. Unqualified names may also resolve to a module function.
    private func namedTransforms(_ reference: NodeID) -> [Int]? {
        let name = tree.text(reference)
        guard let slots = index.overloads[name] else { return nil }
        if tree[reference].kind == .reference, local(name) == nil, localFunctions[name] == nil {
            return slots.filter {
                let fn = index.functions[$0]
                return fn.receiver == nil && (fn.owner == info.owner || fn.owner == nil)
            }
        }
        guard tree[reference].kind == .member, name != "init",
              let qualifier = tree.children(reference).first, let owner = staticBase(qualifier) else { return nil }
        return slots.filter {
            let fn = index.functions[$0]
            return fn.owner == owner && fn.function.kind == .typeMethod
        }
    }

    func getter(_ name: String, owner: ValueType, static isStatic: Bool) -> Int? {
        index.overloads[name]?.first {
            let f = index.functions[$0]
            return f.owner == owner && visible(f) && f.function.kind == (isStatic ? .typeGetter : .getter)
        }
    }

    // A local value or nominal type takes precedence over a module name.
    // Imports are file scoped even when the module index is shared.
    func moduleQualifier(_ base: NodeID) -> String? {
        guard tree[base].kind == .reference, !tree.moduleImports.isEmpty else { return nil }
        let name = tree.text(base)
        guard tree.moduleImports.contains(where: { tree.text($0) == name }),
              local(name) == nil, resolve(name) == nil, localFunctions[name] == nil,
              index.overloads[name] == nil else { return nil }
        return name
    }

    /// Resolve Namespace.method and Module.Namespace.method without
    /// leaking methods into the file's unqualified function lookup.
    func importedMethod(_ base: NodeID, name: String) -> (String, String?)? {
        guard !tree.moduleImports.isEmpty else { return nil }
        let owner = tree.text(base)
        if tree[base].kind == .member, let qualifier = tree.children(base).first,
           let module = moduleQualifier(qualifier) {
            return (owner + "." + name, module)
        }
        guard tree[base].kind == .reference, local(owner) == nil, resolve(owner) == nil,
              localFunctions[owner] == nil, index.overloads[owner] == nil else { return nil }
        return (owner + "." + name, nil)
    }

    func importedProperty(_ base: NodeID, name: String, at id: NodeID) throws -> Value? {
        guard let (qualified, module) = importedMethod(base, name: name) else { return nil }
        return try importedCall(qualified, [], from: module, property: true, at: id)
    }

    private func importedCall(_ name: String, _ args: [Argument], from module: String? = nil,
                              receiver: Value? = nil, property: Bool = false, at id: NodeID) throws -> Value? {
        var match: Int?
        for slot in index.imports.indices {
            let item = index.imports[slot]
            guard item.name == name, module == nil || item.module == module,
                  item.storedGetter == property,
                  item.referenceAPI?.classOwner == receiver?.type.name,
                  item.visible(in: tree) else { continue }
            guard match == nil else { throw error(id, "ambiguous import '\(name)'") }
            match = slot
        }
        guard let slot = match else { return nil }
        let item = index.imports[slot]
        if item.isolatedText, !inMainActorMethod { throw error(id, "property access requires a @MainActor context") }
        guard args.map(\.label) == item.labels else {
            throw error(id, "incorrect argument count or labels for '\(name)'")
        }
        if let api = item.referenceAPI {
            if !item.stringParameters.isEmpty && !index.runtime {
                throw error(id, "String arguments require FTLSRuntime")
            }
            if api.usesStringDictionary, !index.runtime || index.stringMapAccess == nil {
                throw error(id, "dictionary arguments require FTLSRuntime")
            }
            if let owner = api.classOwner, let entry = index.classes[owner] {
                try checkIsolation(entry, at: id)
            }
            let inputs = try zip(args, api.parameters).map { arg, name -> Value in
                guard let type = resolve(name) else { throw error(id, "unknown imported parameter type '\(name)'") }
                return try require(arg.value, type)
            }
            guard let output = resolve(api.result) else { throw error(id, "unknown imported result '\(api.result)'") }
            if let receiver { push(receiver) }
            for value in inputs { push(value) }
            body.code.append(.call(index.functions.count + slot))
            let result = allocate(output)
            if item.signature.swiftError { return try throwingResult(result, at: id) }
            pop(result)
            if index.managed(output) { return try acceptOwned(result, at: id) }
            return result
        }
        if (item.signature.swiftString || item.signature.nullableResult) && !index.runtime {
            throw error(id, "managed results require FTLSRuntime")
        }
        if !index.runtime && (item.collectionResult != nil || !item.collectionParameters.isEmpty) {
            throw error(id, "collection imports require FTLSRuntime")
        }
        if index.stringMapAccess == nil, item.collectionResult == .collection("String", keyed: true) ||
            item.collectionParameters.values.contains(.collection("String", keyed: true)) {
            throw error(id, "String dictionary imports require native dictionary support")
        }
        var inputs: [Value] = []
        var lane = 0
        for (i, arg) in args.enumerated() {
            let string = item.stringParameters.contains(i)
            if string && !index.runtime { throw error(id, "String arguments require FTLSRuntime") }
            let type = item.collectionParameters[i]
                ?? (string ? ValueType.string : .scalar(item.signature.parameters[lane]))
            let nullable = item.signature.nullableTags & (1 << lane) != 0
            inputs.append(try require(arg.value, nullable ? .optional(type) : type))
            lane += (string ? 2 : 1) + (nullable ? 1 : 0)
        }
        for input in inputs { push(input) }
        body.code.append(.call(index.functions.count + slot))
        if item.signature.swiftString || item.signature.nullableResult || item.collectionResult != nil {
            let type = item.collectionResult ?? .string
            let result = allocate(item.signature.nullableResult ? .optional(type) : type)
            pop(result)
            return try acceptOwned(result, at: id)
        }
        if item.signature.swiftOptional {
            let result = allocate(.optional(.scalar(item.signature.moreResults[0])))
            pop(result)
            return result
        }
        return item.signature.result == .void ? .void : scalar(item.signature.result)
    }

    private func arguments(_ nodes: ArraySlice<NodeID>) -> [Argument] {
        nodes.map { id in
            if tree[id].kind == .argument {
                return Argument(label: tree.text(id), value: tree.children(id).first!)
            }
            return Argument(label: "_", value: id)
        }
    }

    /// Same-Self requirement calls must dispatch through the conformer's
    /// witness even if the protocol extension also supplies a default.
    private func callStringWitness(_ id: NodeID, _ args: [Argument]) throws -> Value {
        let name = tree.text(id)
        guard let ext = info.stringExtension, let context = witnessContext, localName == nil, !inDefault else {
            throw error(id, "unsupported protocol requirement call")
        }
        let matches = ext.decl.requirements.indices.filter { i in
            let req = ext.decl.requirements[i]
            return req.name == name && req.parameters.map(\.label) == args.map(\.label)
        }
        guard matches.count == 1, let ordinal = matches.first, ext.decl.requirements[ordinal].stringMethod else {
            throw error(id, "expected one synchronous String requirement '\(name)'")
        }
        guard let slot = ext.decl.witnessSlot(ordinal) else { throw error(id, "unsupported protocol witness offset") }
        let inputs = try args.map { try require($0.value, .string) }
        for value in inputs { push(value) }
        body.code += [.get(context), .get(context + 1)]
        let returnsString = ext.decl.requirements[ordinal].result == "String"
        body.code.append(.witnessString(StringWitness(slot: UInt16(slot), count: UInt8(args.count),
                                                      returnsString: returnsString)))
        guard returnsString else { return .void }
        let result = allocate(.string)
        pop(result)
        return try acceptOwned(result, at: id)
    }

    func call(_ id: NodeID, _ context: ValueType?) throws -> Value {
        let parts = tree.children(id)
        let args = arguments(tree[id].kind == .call ? parts : parts.dropFirst())
        switch tree[id].kind {
        case .call:
            let name = tree.text(id)
            if name == "Array", info.function.kind == .typeGetter,
               tree.storedGetterOffsets.contains(info.function.offset),
               index.overloads[name] != nil || resolve(name) != nil ||
                index.imports.contains(where: { $0.name == name }) {
                throw error(id, "shadowed Array in a static initializer")
            }
            if let place = local(name), case .recordCallback(let type) = place.value.type {
                guard discardedExpression == id, args.count == 1, args[0].label == "_",
                      info.function.kind == .finalMethod, localName == nil, !inDefault else {
                    throw error(id, "expected a standalone callback with one unlabeled record")
                }
                let callback = try read(place, at: id)
                let input = try require(args[0].value, .record(type))
                push(callback)
                push(input)
                body.code.append(.callRecordCallback)
                return .void
            }
            guard local(name) == nil else { throw error(id, "'\(name)' is not callable") }
            guard localName != name else { throw error(id, "recursive local functions are unsupported") }
            if info.stringExtension != nil, localFunctions[name] == nil {
                return try callStringWitness(id, args)
            }
            if let input = setSequence(id) {
                let values = try expr(input)
                guard values.type == .array(.string) else {
                    throw error(input, "expected [String] for a stored Set")
                }
                stringCall(.setFromArray, values)
                let result = allocate(.stringSet)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if name == "Date", tree.importsFoundation, resolve(name) == .date, let slot = index.dateInitializer,
               args.count == 1, args[0].label == "timeIntervalSince1970" {
                push(try require(args[0].value, .scalar(.f64)))
                body.code.append(.call(index.functions.count + slot))
                let result = allocate(.date)
                pop(result)
                return result
            }
            if let fn = localFunctions[name], !inDefault {
                guard args.count == fn.parameters.count, args.allSatisfy({ $0.label == "_" }) else {
                    throw error(id, "expected unlabeled local function arguments")
                }
                let inputs = try zip(args, fn.parameters).map { try require($0.value, $1.type) }
                return try callLocal(fn, inputs, at: id)
            }
            if let entry = index.classes[name] {
                try checkIsolation(entry, at: id)
                let storage = entry.item.fields, parameters = entry.item.parameters
                guard args.map(\.label) == parameters.map(\.label), resolve(name) == .object(name) else {
                    throw error(id, "unsupported class initializer '\(name)'")
                }
                var inputs = try zip(args, parameters).map { arg, parameter in
                    guard let type = resolve(storage[parameter.field].type) else {
                        throw error(id, "unknown class initializer parameter type")
                    }
                    return try require(arg.value, type)
                }
                // Keep earlier owned arguments live for cleanup if a later one
                // throws. Transfer them in stack order once all have succeeded.
                for i in inputs.indices.reversed() where index.managed(inputs[i].type) {
                    if !consumeTemporary(inputs[i]) { inputs[i] = ownedCopy(inputs[i]) }
                }
                let offset = index.functions.count
                body.code += [.literal(.nativeUInt, 0), .call(offset + entry.metadata)]
                for value in inputs { push(value) }
                body.code.append(.call(offset + entry.allocate))
                let result = allocate(.object(name))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if index.overloads[name] == nil, !index.imports.isEmpty,
               let result = try importedCall(name, args, at: id) {
                return result
            }
            if index.runtime, name == "Character", resolve(name) == nil, index.overloads[name] == nil,
               args.count == 1, args[0].label == "_" {
                let item = try require(args[0].value, .scalar(.unicode))
                stringCall(.appendScalar, smallString("".utf8), item)
                let result = allocate(.character)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if index.runtime, name == "Substring", index.overloads[name] == nil, resolve(name) == nil,
               args.count == 1, args[0].label == "_" {
                let value = try require(args[0].value, .string)
                let slice = zero(.substring)
                initializeResult(Value(type: .string, first: slice.first, count: 2), from: value)
                return try acceptOwned(slice, at: id)
            }
            if index.runtime, name == "Array", index.overloads[name] == nil, resolve(name) == nil,
               args.count == 1, args[0].label == "_" {
                return try materializeArray(args[0].value, at: id)
            }
            if index.overloads[name] == nil, args.allSatisfy({ $0.label == "_" }) {
                if name == "abs", args.count == 1 {
                    let value = try expr(args[0].value, expected: context)
                    guard case .scalar(let type) = value.type, type.floating else {
                        throw error(id, "expected floating operand")
                    }
                    push(value)
                    body.code.append(.absolute(type))
                    return scalar(type)
                }
                if (name == "min" || name == "max"), args.count == 2 {
                    let lhs = try expr(args[0].value, expected: context ?? hint(args[1].value))
                    let rhs = try require(args[1].value, lhs.type)
                    guard case .scalar(let type) = lhs.type, type.integer || type.floating else {
                        throw error(id, "expected numeric operands")
                    }
                    let result = snapshot(lhs)
                    push(rhs)
                    push(lhs)
                    body.code += [.binary(name == "min" ? .lt : .ge, type), .branch]
                    copy(rhs, to: result.first)
                    body.code.append(.end)
                    return result
                }
            }
            if let type = resolve(name) {
                if args.count == 1 {
                    let arg = args[0]
                    if type == .fixedInteger, arg.label == "exactly" {
                        return try exactInteger(arg.value, at: id)
                    }
                    if case .scalar(let scalar) = type, scalar == .nativeInt || scalar == .i64,
                       let slot = index.integerInitializers[arg.label] {
                        return try integerInitializer(slot, type: scalar, input: arg.value)
                    }
                }
                switch type {
                case .scalar(.u8) where args.count == 1 && args[0].label == "ascii":
                    guard let byte = asciiByte(args[0].value) else { throw error(id, "expected a single ASCII literal") }
                    body.code.append(.literal(.u8, byte))
                    return scalar(.u8)
                case .scalar(.f64) where index.runtime && args.count == 1 && args[0].label == "_" &&
                    (hint(args[0].value) == .string || tree[args[0].value].kind == .string):
                    let text = try require(args[0].value, .string)
                    stringCall(.parseDouble, text)
                    let result = allocate(.optional(.scalar(.f64)))
                    pop(result)
                    return result
                case .scalar(let s) where (s.integer || s.floating) && args.count == 1 && args[0].label == "_":
                    let child = args[0].value
                    let literalContext = tree[child].kind == .integer || s.floating
                    let value = try expr(child, expected: hint(child) ?? (literalContext ? type : nil))
                    if index.runtime, s == .nativeInt, value.type == .substring || value.type == .string {
                        stringCall(.parseInt, value)
                        let result = allocate(.optional(.scalar(.nativeInt)))
                        pop(result)
                        return result
                    }
                    guard case .scalar(let from) = value.type, from.integer || from.floating else {
                        throw error(id, "expected numeric argument")
                    }
                    if s == from { return value }
                    if index.runtime, from == .f64, s == .i64 || s == .nativeInt {
                        stringCall(.integerDouble, value)
                        if s != .i64 { body.code.append(.convert(.i64, s)) }
                        return scalar(s)
                    }
                    if index.target == .wasm, from.floating, s.integer, s.bits >= 32 {
                        push(value)
                        body.code.append(.convert(from, s))
                        return scalar(s)
                    }
                    if s.integer {
                        guard from.integer else { throw error(id, "expected integer argument") }
                        return checkedConversion(value, from: from, to: s)
                    }
                    push(value)
                    body.code.append(.convert(from, s))
                    return scalar(s)
                case .string where args.count == 1 && args[0].label == "_":
                    return try stringConversion(args[0].value, at: id)
                case .string where args.map(\.label) == ["repeating", "count"]:
                    let text = try require(args[0].value, .string)
                    let count = try require(args[1].value, intType)
                    stringCall(.repeating, text, count)
                    let result = allocate(.string)
                    pop(result)
                    return try acceptOwned(result, at: id)
                case .string where [["_", "radix"], ["_", "radix", "uppercase"]].contains(args.map(\.label)):
                    return try integerText(args[0].value, radix: args[1].value,
                                           uppercase: args.count == 3 ? args[2].value : nil)
                case .string where args.map(\.label) == ["decoding", "as"]:
                    let encoding = args[1].value
                    guard tree[encoding].kind == .member, tree.text(encoding) == "self",
                          let owner = tree.children(encoding).first, tree[owner].kind == .reference,
                          tree.text(owner) == "UTF8", local("UTF8") == nil, resolve("UTF8") == nil else {
                        throw error(id, "expected UTF8.self")
                    }
                    let bytes = try require(args[0].value, .array(.byte))
                    stringCall(.decode, bytes)
                    let result = allocate(.string)
                    pop(result)
                    return try acceptOwned(result, at: id)
                case .vector(let n, let s): return try vector(n, s, args, at: id)
                case .record: return try construct(type, args, at: id)
                default: throw error(id, "unsupported constructor '\(name)'")
                }
            }
            if ["SIMD2", "SIMD3", "SIMD4"].contains(name), let count = Int(name.suffix(1)) {
                let element = context?.payload.element ?? args.lazy.compactMap { self.hint($0.value)?.element }.first
                return try vector(count, element, args, at: id)
            }
            if let owner = info.owner, let slots = index.overloads[name],
               slots.contains(where: { index.functions[$0].owner == owner }) {
                if localName != nil, let receiver {
                    // The local template has no escaping uses, cannot write
                    // managed fields and never calls mutating methods.
                    return try invoke(name, owner, snapshot(receiver.value), nil, args, context: context, at: id)
                }
                let base = try receiver.map { try read($0, at: id) }
                return try invoke(name, owner, base, receiver, args, context: context, at: id)
            }
            return try invoke(name, nil, nil, nil, args, context: context, at: id)
        case .invoke:
            let member = parts.first!
            if index.runtime, tree[member].kind == .array, let child = tree.children(member).first,
               tree.children(member).count == 1, tree[child].kind == .reference,
               local(tree.text(child)) == nil, let element = ArrayElement(rawValue: "[" + tree.text(child) + "]"),
               args.map(\.label) == ["repeating", "count"] {
                let value = try require(args[0].value, element.type)
                let count = try require(args[1].value, intType)
                arrayCall(element, .make, value, count)
                let result = allocate(.array(element))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if tree[member].kind == .member {
                let base = tree.children(member).first
                let owner = base.map { staticBase($0) } ?? context?.payload
                if let owner, let fields = index.payloads[owner],
                   let tag = index.cases[owner]?.firstIndex(of: tree.text(member)) {
                    let label = index.payloadLabels[owner]?[tag] ?? "_"
                    guard let field = fields[tag], args.count == 1, args[0].label == label else {
                        throw error(id, label == "_" ? "expected one unlabeled associated value"
                            : "expected one associated value labeled '\(label)'")
                    }
                    let result = zero(owner)
                    body.code += [.literal(.i32, UInt64(tag)), .set(result.first)]
                    initializeResult(project(result, field), from: try require(args[0].value, field.type))
                    return index.managed(owner) ? try acceptOwned(result, at: id) : result
                }
            }
            guard tree[member].kind == .member, let base = tree.children(member).first else {
                throw error(id, "expected a method")
            }
            let name = tree.text(member)
            if index.standalone, let predicate = ArrayPredicate(rawValue: name),
               args.count == 1, args[0].label == (predicate == .filter ? "_" : "where"),
               tree[args[0].value].kind == .reference, local(tree.text(args[0].value)) == nil,
               let helper = localFunctions[tree.text(args[0].value)] {
                let source = try expr(base)
                guard case .inlineArray(let element) = source.type,
                      helper.parameters.map(\.type) == [element], helper.result.type == .bool else {
                    throw error(id, "expected a local predicate from array element to Bool")
                }
                return try inlinePredicate(id, predicate, source, element, base: base) { item in
                    try callLocal(helper, [item], at: id)
                }
            }
            if name == "allSatisfy", args.count == 1, args[0].label == "_",
               tree[args[0].value].kind == .reference, local(tree.text(args[0].value)) == nil,
               localFunctions[tree.text(args[0].value)] == nil, let slots = index.overloads[tree.text(args[0].value)] {
                // Fuse dropFirst with iteration over the original array.
                var input = base
                if tree[base].kind == .invoke, tree.children(base).count == 1,
                   let method = tree.children(base).first, tree[method].kind == .member, tree.text(method) == "dropFirst",
                   let collection = tree.children(method).first { input = collection }
                let source = try expr(input)
                let type: ValueType
                if source.type == .splitParts { type = .substring }
                else if case .array(let element) = source.type { type = element.type }
                else { throw error(base, "expected an array") }
                let matches = slots.filter { slot in
                    let fn = index.functions[slot]
                    return visible(fn) && fn.receiver == nil && (fn.owner == info.owner || fn.owner == nil) &&
                        fn.parameters.count == 1 && fn.parameters[0].type == type && !fn.function.isThrowing && fn.result == .bool
                }
                guard matches.count == 1, let slot = matches.first else { throw error(id, "expected one predicate") }
                return try transform(id, context, predicate: (source, slot, nil), skippingFirst: input != base)
            }
            if name == "first", args.count == 1, args[0].label == "where",
               tree[args[0].value].kind == .member, let receiver = tree.children(args[0].value).first {
                let source = try expr(base)
                guard case .array(let element) = source.type else { throw error(base, "expected an array") }
                let bound = try expr(receiver)
                let matches = (index.overloads[tree.text(args[0].value)] ?? []).filter { slot in
                    let fn = index.functions[slot]
                    return fn.receiver == bound.type && !fn.mutates && visible(fn) && !fn.function.isThrowing &&
                        fn.parameters.count == 1 && fn.parameters[0].type == element.type && fn.result == .bool
                }
                guard matches.count == 1, let slot = matches.first else { throw error(id, "expected one bound predicate") }
                return try transform(id, context, predicate: (source, slot, bound))
            }
            if name == "map", args.count == 1, args[0].label == "_",
               tree[args[0].value].kind == .member, tree.text(args[0].value) == "init",
               let type = tree.children(args[0].value).first, staticBase(type) == .string {
                if tree[base].kind == .member, tree.text(base) == "first", let split = tree.children(base).first,
                   let (input, separator) = try splitOperands(split) {
                    stringCall(.splitHead, input, separator)
                    let result = allocate(.optional(.string))
                    pop(result)
                    return try acceptOwned(result, at: id)
                }
                if let (input, separator) = try splitOperands(base, allowOmitFlag: true) {
                    // The mapped result owns Strings, so no original slice
                    // indices need to survive the split.
                    if let flag = try splitOmission(base) {
                        stringCall(.splitOmitting, input, separator, flag)
                    } else { stringCall(.splitStrings, input, separator) }
                    let result = allocate(.array(.string))
                    pop(result)
                    return try acceptOwned(result, at: id)
                }
            }
            if name == "uppercased", args.isEmpty, tree[base].kind == .invoke, tree.children(base).count == 2,
               let prefix = tree.children(base).first, tree.text(prefix) == "prefix",
               let input = tree.children(prefix).first, let count = tree.children(base).last,
               tree[count].kind != .argument, index.runtime {
                let value = try require(input, .string)
                stringCall(.uppercasePrefix, value, try require(count, .scalar(.nativeInt)))
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if (name == "map" || name == "mapValues"), args.count == 1, args[0].label == "_",
               tree[args[0].value].kind == .member, let qualifier = tree.children(args[0].value).first,
               let owner = staticBase(qualifier), case .record(let item) = owner,
               index.nativeUnions[item] != nil, let fields = index.payloads[owner],
               let tag = index.cases[owner]?.firstIndex(of: tree.text(args[0].value)),
               let field = fields[tag], field.type == .string {
                if name == "mapValues" {
                    guard index.stringMapAccess != nil else { throw error(id, "expected a String dictionary") }
                    let source = try require(base, .collection("String", keyed: true))
                    return try mapDictionary(source, item: "String", target: item, compact: false, at: id) { input in
                        let value = self.zero(owner)
                        self.body.code += [.literal(.i32, UInt64(tag)), .set(value.first)]
                        self.copy(input, to: value.first + field.first)
                        return value
                    }
                }
                let source = try require(base, .array(.string))
                let output = allocate(.collection(item, keyed: false))
                collectionCall(.makeList, item: item)
                pop(output)
                let i = zero(.scalar(.nativeInt))
                arrayCall(.string, .count, source)
                let count = scalar(.nativeInt)
                body.code += [.loop, .get(i.first), .get(count.first), .binary(.lt, .nativeInt), .test]
                let mark = temporaries.count
                let result = zero(owner)
                body.code += [.literal(.i32, UInt64(tag)), .set(result.first)]
                arrayCall(.string, .get, source, i)
                pop(project(result, field))
                _ = try acceptOwned(result, at: id)
                try storeCell(output, key: nil, item: result, unique: false, at: id)
                _ = endOperands(mark, preserving: .void)
                body.code += [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt),
                              .set(i.first), .repeatLoop]
                return try acceptOwned(output, at: id)
            }
            if name == "flatMap" || name == "map", args.count == 1, args[0].label == "_",
               let slots = namedTransforms(args[0].value) {
                let input = try expr(base)
                guard case .optional(let payload) = input.type else { throw error(id, "expected an Optional") }
                let matches = slots.filter { slot in
                    let fn = index.functions[slot]
                    return visible(fn) && !fn.function.isThrowing && fn.parameters.count == 1 &&
                        fn.parameters[0].type == payload && fn.result != .void &&
                        (fn.result.payload != fn.result) == (name == "flatMap")
                }
                guard matches.count == 1, let slot = matches.first else { throw error(id, "expected a unique \(name) function") }
                body.code += [.get(input.first), .branch]
                let mark = temporaries.count
                let item = Value(type: payload, first: input.first + 1, count: input.count - 1)
                let result = try emitCall(slot, nil, [item], at: id)
                return try finishOptional(result, mark: mark, at: id)
            }
            if name == "compactMap", args.count == 1, args[0].label == "_",
               tree[args[0].value].kind == .functionReference,
               let initializer = tree.children(args[0].value).first, tree.text(initializer) == "init",
               let qualifier = tree.children(initializer).first, let owner = staticBase(qualifier),
               case .record(let target) = owner, index.listAccessors[target] != nil {
                let source = try expr(base)
                guard case .collection(let item, false) = source.type else {
                    throw error(id, "expected a native array input")
                }
                let matches = index.functions.indices.filter { slot in
                    let fn = index.functions[slot]
                    return fn.initializer && fn.owner == owner && fn.result == .optional(owner) &&
                        fn.parameters.count == 1 && fn.parameters[0].label == tree.text(args[0].value) &&
                        fn.parameters[0].type == .record(item) && visible(fn)
                }
                guard matches.count == 1, let slot = matches.first else {
                    throw error(id, "expected an unambiguous failable initializer")
                }
                return try mapCollection(source, item: item, target: target, compact: true, at: id) { input in
                    try self.emitCall(slot, nil, [input], at: id)
                }
            }
            if name == "flatMap" || name == "map", args.count == 1, args[0].label == "_",
               tree[args[0].value].kind == .functionReference,
               let initializer = tree.children(args[0].value).first, tree.text(initializer) == "init",
               let qualifier = tree.children(initializer).first, let type = staticBase(qualifier), index.runtime {
                let value = try expr(base)
                guard case .optional(let payload) = value.type else { throw error(id, "expected an optional input") }
                body.code += [.get(value.first), .branch]
                let mark = temporaries.count
                let input = Value(type: payload, first: value.first + 1, count: value.count - 1)
                let label = tree.text(args[0].value)
                let result: Value
                if name == "flatMap", label == "rawValue", payload == .string, let names = index.stringRawValues[type], names.count <= 64 {
                    result = try rawEnum(type, names, input, at: id)
                } else if type == .date, tree.importsFoundation, name == "map", label == "timeIntervalSince1970",
                          payload == .scalar(.f64), let slot = index.dateInitializer {
                    push(input)
                    body.code.append(.call(index.functions.count + slot))
                    result = allocate(.date)
                    pop(result)
                } else {
                    let matches = index.functions.indices.filter { slot in
                        let fn = index.functions[slot]
                        return fn.initializer && fn.owner == type && fn.result == (name == "map" ? type : .optional(type)) &&
                            fn.parameters.count == 1 && fn.parameters[0].label == label &&
                            fn.parameters[0].type == payload && visible(fn)
                    }
                    guard matches.count == 1, let slot = matches.first else {
                        throw error(id, "expected an unambiguous initializer for \(name)")
                    }
                    result = try emitCall(slot, nil, [input], at: id)
                }
                return try finishOptional(result, mark: mark, at: id)
            }
            if name == "Scalar", tree[base].kind == .reference, tree.text(base) == "Unicode",
               local("Unicode") == nil, resolve("Unicode") == nil,
               args.count == 1, args[0].label == "_" {
                return try unicodeScalar(args[0].value, expected: context)
            }
            if let module = moduleQualifier(base) {
                guard let result = try importedCall(name, args, from: module, at: id) else {
                    throw error(id, "no imported function '\(module).\(name)'")
                }
                return result
            }
            if let (qualified, module) = importedMethod(base, name: name),
               let result = try importedCall(qualified, args, from: module, at: id) { return result }
            if name == "contains", args.count == 1, args[0].label == "_", tree[args[0].value].kind == .string,
               let (text, separator) = try splitOperands(base) {
                let part = try require(args[0].value, .string)
                stringCall(.splitContains, text, separator, part)
                return scalar(.bool)
            }
            if name == "makeIterator", args.isEmpty, index.runtime {
                let array = try require(base, .array(.byte))
                let result = zero(.byteIterator)
                initializeResult(Value(type: array.type, first: result.first, count: 1), from: array)
                return try acceptOwned(result, at: id)
            }
            if name == "next", args.isEmpty, let target = place(base), target.value.type == .byteIterator {
                guard target.mutable, localName == nil, !inDefault else { throw error(id, "expected a mutable iterator") }
                try checkRead(target.value, at: id)
                let array = Value(type: .array(.byte), first: target.value.first, count: 1)
                let offset = Value(type: .scalar(.nativeInt), first: array.first + 1, count: 1)
                let result = zero(.optional(.scalar(.u8)))
                push(offset)
                arrayCall(.byte, .count, array)
                body.code += [.binary(.lt, .nativeInt), .branch]
                arrayCall(.byte, .get, array, offset)
                body.code += [.set(result.first + 1), .literal(.bool, 1), .set(result.first),
                              .get(offset.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt), .set(offset.first), .end]
                return result
            }
            if name == "isSubset", args.map(\.label) == ["of"],
               let lhs = setSequence(base), let rhs = setSequence(args[0].value) {
                let a = try require(lhs, .array(.string))
                let b = try require(rhs, .array(.string))
                stringCall(.subset, a, b)
                return scalar(.bool)
            }
            if name == "contains", tree[base].kind == .binary, ["...", "..<"].contains(tree.text(base)),
               args.count == 1, args[0].label == "_" {
                return try rangeContains(base, argument: args[0].value)
            }
            if let type = staticBase(base) {
                if let child = index.resolve(type.name + "." + name), index.records[child.name] != nil {
                    return try construct(child, args, at: id)
                }
                return try invoke(name, type, nil, nil, args, context: context, at: id)
            }
            if name == "init", tree.text(base) == "self", info.initializer, let receiver {
                guard possiblyInitialized.isDisjoint(with: receiver.value.slots), loopDepth == 0 || terminalDelegation == id else { throw error(id, "self already initialized") }
                let value = try construct(receiver.value.type, args, at: id)
                if case .optional(let payload) = value.type {
                    guard case .optional = info.result, payload == receiver.value.type else {
                        throw error(id, "a nonfailable initializer cannot delegate to a failable initializer")
                    }
                    body.code += [.get(value.first), .not, .branch]
                    try failInitializer(at: id)
                    body.code.append(.end)
                    guard !index.managed(payload) || consumeTemporary(value) else {
                        throw error(id, "expected owned initializer result")
                    }
                    copy(Value(type: payload, first: value.first + 1, count: value.count - 1), to: receiver.value.first)
                } else { initializeResult(receiver.value, from: value) }
                initialized.formUnion(receiver.value.slots)
                possiblyInitialized.formUnion(receiver.value.slots)
                return .void
            }
            if name == "append", args.count == 1, ["_", "contentsOf"].contains(args[0].label),
               tree[base].kind == .member, tree.text(base) == "unicodeScalars",
               let storage = tree.children(base).first, let target = place(storage), target.value.type == .string {
                guard discardedExpression == id, target.mutable, !inDefault, localName == nil else {
                    throw error(id, "unicodeScalars.append requires a mutable String")
                }
                try checkRead(target.value, at: id)
                let input = args[0].value
                if args[0].label == "contentsOf" {
                    let parts = tree.children(input)
                    guard tree[input].kind == .subscriptCall, parts.count == 2, let range = parts.last,
                          tree[range].kind == .binary, tree.text(range) == "..<" else {
                        throw error(input, "expected a half-open slice of Unicode scalars")
                    }
                    let scalars = try require(parts.first!, .array(.unicode))
                    let bounds = tree.children(range)
                    let start = try require(bounds.first!, intType)
                    let end = try require(bounds.last!, intType)
                    stringCall(.appendScalars, target.value, scalars, start, end)
                } else {
                    let element = try require(input, .scalar(.unicode))
                    stringCall(.appendScalar, target.value, element)
                }
                pop(target.value)
                return .void
            }
            if name == "append", args.count == 1, args[0].label == "_",
               let target = place(base), target.value.type == .string {
                guard discardedExpression == id, target.mutable, !inDefault, localName == nil else {
                    throw error(id, "String.append requires mutable storage")
                }
                try checkRead(target.value, at: id)
                let text = try expr(args[0].value, expected: .string)
                guard text.type == .string || text.type == .character else { throw error(id, "expected String or Character") }
                stringCall(.append, target.value, text)
                pop(target.value)
                return .void
            }
            if let target = place(base), target.value.type == .substring,
               name == "removeFirst" || name == "removeLast", args.isEmpty {
                guard discardedExpression == id, target.mutable else {
                    throw error(id, "expected mutable Substring and discarded result")
                }
                try checkRead(target.value, at: id)
                let origin = target.value.first + 2
                if name == "removeFirst" {
                    stringCall(.removeFirstSlice, target.value)
                    body.code += [.get(origin), .binary(.add, .nativeInt), .set(origin)]
                } else {
                    stringCall(.removeLast, target.value)
                }
                pop(Value(type: .string, first: target.value.first, count: 2))
                return .void
            }
            if let target = place(base), target.value.type == .string, name == "removeLast", args.isEmpty {
                guard discardedExpression == id, target.mutable else {
                    throw error(id, "String.removeLast requires a mutable String and a discarded result")
                }
                try checkRead(target.value, at: id)
                stringCall(.removeLast, target.value)
                pop(target.value)
                return .void
            }
            if name == "append", args.count == 1, args[0].label == "_",
               let target = place(base), case .inlineArray(let element) = target.value.type {
                try appendInline(target, element, args[0].value, at: id)
                return .void
            }
            if let target = place(base), case .collection(let item, false) = target.value.type,
               name == "append", args.count == 1, args[0].label == "_" {
                guard discardedExpression == id, target.mutable, !inDefault, localName == nil else {
                    throw error(id, "append requires a mutable array")
                }
                try checkRead(target.value, at: id)
                let element = try require(args[0].value, .record(item))
                try storeCell(target.value, key: nil, item: element, unique: false, at: id)
                return .void
            }
            if ["append", "insert", "removeFirst"].contains(name), let target = place(base), target.value.type.isArray {
                let element = try arrayMutation(target, at: base)
                if name == "append", args.count == 1, args[0].label == "_" {
                    let newValue = try require(args[0].value, element.type)
                    arrayCall(element, .append, target.value, newValue)
                    pop(target.value)
                    return .void
                }
                if name == "insert", args.map(\.label) == ["_", "at"] {
                    let item = try require(args[0].value, element.type)
                    let offset = try require(args[1].value, intType)
                    arrayCall(element, .insert, target.value, item, offset)
                    pop(target.value)
                    return .void
                }
                if name == "removeFirst", args.isEmpty {
                    arrayCall(element, .removeFirst, target.value)
                    let first = try arrayItem(element, at: id)
                    pop(target.value)
                    return first
                }
                throw error(id, "unsupported Array method")
            }
            if name == "insert", args.map(\.label) == ["charactersIn"], tree.importsFoundation,
               let target = place(base), target.value.type == .allowedCharacters {
                guard discardedExpression == id, target.mutable, !inDefault, localName == nil else {
                    throw error(id, "expected a mutable CharacterSet")
                }
                try checkRead(target.value, at: id)
                stringCall(.append, target.value, try require(args[0].value, .string))
                pop(target.value)
                return .void
            }
            if name == "split", args.map(\.label) == ["separator", "maxSplits"],
               let (text, separator) = try splitOperands(id, allowOmitFlag: true) {
                stringCall(.limitedSplit, text, separator, try require(args[1].value, .scalar(.nativeInt)))
                let result = allocate(.array(.string))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if name == "split", args.map(\.label) == ["separator", "omittingEmptySubsequences"],
               let (text, separator) = try splitOperands(id, allowOmitFlag: true) {
                let omit = try require(args[1].value, .bool)
                let origin = text.type == .substring ? Value(type: .scalar(.nativeInt), first: text.first + 2, count: 1)
                    : zero(.scalar(.nativeInt))
                stringCall(.splitParts, text, separator, omit, origin)
                let result = allocate(.splitParts)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if name == "joined", args.isEmpty || args.map(\.label) == ["separator"],
               tree[base].kind == .invoke, let method = tree.children(base).first,
               tree[method].kind == .member, tree.text(method) == "dropLast", let source = tree.children(method).first {
                let drop = arguments(tree.children(base).dropFirst())
                guard drop.isEmpty || drop.map(\.label) == ["_"] else { throw error(base, "expected a drop count") }
                let input = try expr(source, expected: .array(.string))
                let array = input.type == .splitParts ? splitStrings(input) : input
                guard array.type == .array(.string) else { throw error(source, "expected a sequence of strings") }
                let count: Value
                if let arg = drop.first {
                    count = try require(arg.value, .scalar(.nativeInt))
                    // The receiver must finish evaluating before joined's
                    // separator, even when the two operations share a call.
                    body.code += [.get(count.first), .literal(.nativeInt, 0),
                                  .binary(.lt, .nativeInt), .branch, .unreachable, .end]
                } else {
                    body.code.append(.literal(.nativeInt, 1))
                    count = scalar(.nativeInt)
                }
                let separator = args.isEmpty ? smallString("".utf8) : try require(args[0].value, .string)
                stringCall(.joinDroppingLast, array, count, separator)
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if name == "joined", args.map(\.label) == ["separator"], tree[base].kind == .subscriptCall,
               tree.children(base).count == 2, let source = tree.children(base).first,
               let range = tree.children(base).last, tree[range].kind == .partialRange,
               tree.text(range) == "from", let start = tree.children(range).first {
                let input = try expr(source, expected: .array(.string))
                let array = input.type == .splitParts ? splitStrings(input) : input
                guard array.type == .array(.string) else { throw error(source, "expected a sequence of strings") }
                let offset = try require(start, .scalar(.nativeInt))
                stringCall(.joinSuffix, array, offset, try require(args[0].value, .string))
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            let value = try expr(base)
            // A concrete String extension can shadow a collection method
            // such as prefix(_:). Check the visible signature before using
            // a built-in implementation. Probe without evaluating the input.
            if value.type == .string, args.count == 1, context == nil || context?.payload == .string,
               index.overloads[name]?.contains(where: {
                   let candidate = index.functions[$0]
                   return candidate.directStringMethod && candidate.parameters[0].label == args[0].label &&
                       visible(candidate)
               }) == true, conversionCost(args[0].value, to: intType) != nil {
                return try invoke(name, value.type, value, place(base), args, context: context, at: id)
            }
            if value.type == .string || value.type == .substring, name == "drop", args.map(\.label) == ["while"],
               tree[args[0].value].kind == .keyPath, let path = tree.children(args[0].value).first,
               tree[path].kind == .member, tree.text(path) == "isWhitespace",
               let root = tree.children(path).first, tree[root].kind == .reference, tree.text(root) == "$0" {
                stringCall(.dropWhitespace, value)
                if value.type == .substring { body.code += [.get(value.first + 2), .binary(.add, .nativeInt)] }
                let result = allocate(.substring)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string, name == "split", args.map(\.label) == ["whereSeparator"],
               tree[args[0].value].kind == .keyPath, let path = tree.children(args[0].value).first,
               tree[path].kind == .member, tree.text(path) == "isWhitespace",
               let root = tree.children(path).first, tree[root].kind == .reference, tree.text(root) == "$0" {
                stringCall(.splitWhitespace, value)
                let result = allocate(.array(.string))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string, name == "components", index.hasFoundationExtensions,
               args.count == 1, args[0].label == "separatedBy" {
                stringCall(.components, value, try require(args[0].value, .string))
                let result = allocate(.array(.string))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string, name == "addingPercentEncoding", tree.importsFoundation,
               args.map(\.label) == ["withAllowedCharacters"] {
                stringCall(.percentEncode, value, try require(args[0].value, .allowedCharacters))
                let result = allocate(.optional(.string))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string, name == "replacingOccurrences", tree.importsFoundation,
               args.map(\.label) == ["of", "with"] {
                stringCall(.replaceOccurrences, value, try require(args[0].value, .string), try require(args[1].value, .string))
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string, name == "trimmingCharacters", tree.importsFoundation,
               args.map(\.label) == ["in"], tree[args[0].value].kind == .member,
               tree.children(args[0].value).isEmpty, tree.text(args[0].value) == "whitespacesAndNewlines" {
                stringCall(.trimWhitespace, value)
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string, name == "replacing", args.map(\.label) == ["_", "with"] {
                stringCall(.replacing, value, try require(args[0].value, .string), try require(args[1].value, .string))
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type.characters, name == "dropFirst", args.isEmpty || args.map(\.label) == ["_"] {
                let count: Value
                if let first = args.first { count = try require(first.value, intType) }
                else {
                    body.code.append(.literal(.nativeInt, 1))
                    count = scalar(.nativeInt)
                }
                return try droppingCharacters(value, count: count, at: id)
            }
            if value.type == .string, name == "prefix", args.map(\.label) == ["_"] {
                stringCall(.prefix, value, try require(args[0].value, .scalar(.nativeInt)))
                body.code.append(.literal(.nativeInt, 0))
                let result = allocate(.substring)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string || value.type == .substring, name == "dropFirst", args.map(\.label) == ["_"] {
                return try droppingCharacters(value, count: require(args[0].value, intType), at: id)
            }
            if value.type == .stringSet, name == "contains", args.map(\.label) == ["_"] {
                stringCall(.setContains, value, try require(args[0].value, .string))
                return scalar(.bool)
            }
            if case .collection(let item, false) = value.type, name == "contains",
               args.map(\.label) == ["_"], index.cases[.record(item)] != nil || index.wordRecords[item]?.rawString == true {
                let needle = try require(args[0].value, .record(item))
                let found = zero(.bool)
                let mark = temporaries.count
                try forEachElement(value, item: item, at: id) { element in
                    let same = try self.binary("==", element, needle, at: id)
                    self.body.code += [.get(same.first), .branch]
                    for temporary in self.temporaries[mark...].reversed() { self.manage(temporary, copy: false) }
                    self.body.code += [.literal(.bool, 1), .set(found.first), .breakLoop, .end]
                }
                return found
            }
            if value.type == .array(.string), name == "contains", args.map(\.label) == ["_"] {
                // A literal can be contextualized as [Substring]. A stored
                // [String] cannot accept a Substring argument implicitly.
                let needle = args[0].value
                if tree[base].kind == .array, tree.children(base).allSatisfy({ tree[$0].kind == .string }),
                   hint(needle) == .substring {
                    stringCall(.arrayContains, value, try require(needle, .substring))
                } else {
                    stringCall(.arrayContains, value, try require(needle, .string))
                }
                return scalar(.bool)
            }
            if value.type == .array(.string), name == "joined", args.isEmpty || args.map(\.label) == ["separator"] {
                let separator = args.isEmpty ? smallString("".utf8) : try require(args[0].value, .string)
                stringCall(.join, value, separator)
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if args.isEmpty, (value.type == .string && name == "dropFirst") ||
                (value.type == .substring && (name == "dropFirst" || name == "dropLast")) {
                let result = allocate(.substring)
                if name == "dropFirst" {
                    stringCall(.sliceTail, value)
                    pop(result)
                    if value.type == .substring {
                        body.code += [.get(result.first + 2), .get(value.first + 2), .binary(.add, .nativeInt), .set(result.first + 2)]
                    }
                } else {
                    stringCall(.dropLast, value)
                    pop(Value(type: .string, first: result.first, count: 2))
                    body.code += [.get(value.first + 2), .set(result.first + 2)]
                }
                return try acceptOwned(result, at: id)
            }
            if value.type == .substring || value.type == .string, name == "range", index.hasFoundationExtensions,
               args.count == 1, args[0].label == "of" {
                stringCall(.range, value, try require(args[0].value, .string))
                let result = allocate(.optional(.stringRange))
                pop(result)
                if value.type == .substring {
                    for slot in [result.first + 1, result.first + 2] {
                        body.code += [.get(slot), .get(value.first + 2), .binary(.add, .nativeInt), .set(slot)]
                    }
                }
                return result
            }
            if value.type == .string || value.type == .substring, name == "firstIndex" || name == "lastIndex", args.count == 1, args[0].label == "of" {
                let key = args[0].value
                guard tree[key].kind == .string, Self.scalarLiteral(tree.text(key)) != nil else {
                    throw error(key, "expected single-scalar Character literal")
                }
                stringCall(name == "firstIndex" ? .firstIndex : .lastIndex, value, try require(key, .string))
                let result = allocate(.optional(.stringIndex))
                body.code += [.set(result.first + 1), .get(result.first + 1), .literal(.nativeInt, 0),
                              .binary(.ge, .nativeInt), .set(result.first)]
                if value.type == .substring {
                    body.code += [.get(result.first + 1), .get(value.first + 2), .binary(.add, .nativeInt), .set(result.first + 1)]
                }
                return result
            }
            if index.runtime, value.type == .scalar(.f64), name == "rounded" {
                if args.isEmpty {
                    stringCall(.roundDouble, value)
                } else {
                    guard args.count == 1, args[0].label == "_", tree[args[0].value].kind == .member,
                          tree.children(args[0].value).isEmpty, tree.text(args[0].value) == "towardZero" else {
                        throw error(id, "unsupported floating-point rounding rule")
                    }
                    stringCall(.truncateDouble, value)
                }
                return scalar(.f64)
            }
            if value.type == .string || value.type == .substring, name == "index", args.count == 1, args[0].label == "after" {
                let position = try require(args[0].value, .stringIndex)
                if value.type == .substring {
                    body.code += [.get(position.first), .get(value.first + 2), .binary(.sub, .nativeInt)]
                    stringCall(.indexAfter, value, scalar(.nativeInt))
                    body.code += [.get(value.first + 2), .binary(.add, .nativeInt)]
                } else { stringCall(.indexAfter, value, position) }
                let result = allocate(.stringIndex)
                pop(result)
                return result
            }
            if value.type == .string || value.type == .substring, args.isEmpty, name == "uppercased" || name == "lowercased" {
                stringCall(name == "uppercased" ? .uppercase : .lowercase, value)
                let result = allocate(.string)
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if value.type == .string || value.type == .substring, args.count == 1, args[0].label == "_",
               let operation = StringOperation(rawValue: name), [.hasPrefix, .hasSuffix, .contains].contains(operation) {
                let operand = try expr(args[0].value, expected: .string)
                guard operand.type == .string || (operation == .contains && operand.type == .character) else {
                    throw error(id, "expected a String or Character operand")
                }
                stringCall(operation, value, operand)
                return scalar(.bool)
            }
            if args.isEmpty {
                if case .scalar(let s) = value.type, s.floating, name == "squareRoot" {
                    push(value)
                    body.code.append(.squareRoot(s))
                    return scalar(s)
                }
                if case .vector(let count, let s) = value.type, name == "sum", s.floating {
                    body.code.append(.get(value.first))
                    for i in 1..<count { body.code += [.get(value.first + i), .binary(.add, s)] }
                    return scalar(s)
                }
            }
            if case .object(let owner) = value.type, let entry = index.classes[owner],
               let result = try importedCall(owner + "." + name, args, from: entry.module, receiver: value, at: id) {
                return result
            }
            return try invoke(name, value.type, value, place(base), args, context: context, at: id)
        case .subscriptCall:
            let base = try scalarReceiver(parts.first!)
            if base.type == .substring || base.type == .string, args.count == 1, args[0].label == "_",
               tree[args[0].value].kind == .binary, ["...", "..<"].contains(tree.text(args[0].value)) {
                let range = args[0].value
                let bounds = tree.children(range)
                let lower = try require(bounds.first!, .stringIndex)
                let upper = try require(bounds.last!, .stringIndex)
                func localOffset(_ index: Value) -> Value {
                    guard base.type == .substring else { return index }
                    body.code += [.get(index.first), .get(base.first + 2), .binary(.sub, .nativeInt)]
                    return scalar(.nativeInt)
                }
                body.code.append(.literal(.bool, tree.text(range) == "..." ? 1 : 0))
                let inclusive = scalar(.bool)
                stringCall(.sliceBounds, base, localOffset(lower), localOffset(upper), inclusive)
                let result = allocate(.substring)
                body.code.append(.get(lower.first))
                pop(result)
                return try acceptOwned(result, at: id)
            }
            if base.type == .substring || base.type == .string, args.count == 1, tree[args[0].value].kind == .partialRange,
               let bound = tree.children(args[0].value).first,
               let op = StringOperation(rawValue: tree.text(args[0].value)), [.from, .before, .through].contains(op) {
                let position = try require(bound, .stringIndex)
                let result = zero(.substring)
                let origin = result.first + 2
                if base.type == .substring { body.code += [.get(base.first + 2), .set(origin)] }
                body.code += [.get(position.first), .get(origin), .binary(.sub, .nativeInt)]
                stringCall(op, base, scalar(.nativeInt))
                pop(Value(type: .string, first: result.first, count: 2))
                if op == .from { body.code += [.get(position.first), .set(origin)] }
                return try acceptOwned(result, at: id)
            }
            if case .collection(let item, let keyed) = base.type, args.count == 1, args[0].label == "_" {
                let key = try require(args[0].value, keyed ? .string : intType)
                return try readCell(base, item: item, keyed: keyed, key: key, at: id)
            }
            if base.type == .splitParts, args.count == 1, args[0].label == "_" {
                let offset = try require(args[0].value, intType)
                return try acceptOwned(splitItem(base, offset), at: id)
            }
            if base.type.characters, args.count == 1, args[0].label == "_" {
                return try characterSubscript(base, args[0].value, at: id)
            }
            if case .inlineArray(let element) = base.type, args.count == 1, args[0].label == "_" {
                let node = args[0].value
                let literal = tree[node].kind == .integer ? Int(tree.text(node)) : nil
                return try inlineRead(base, element, require(node, intType), literal: literal)
            }
            if case .array(let element) = base.type, args.count == 1, args[0].label == "_" {
                let offset = try require(args[0].value, intType)
                arrayCall(element, .get, base, offset)
                return try arrayItem(element, at: id)
            }
            if case .vector(_, let type) = base.type, args.count == 1, args[0].label == "_" {
                let index = try require(args[0].value, intType)
                let output = allocate(.scalar(type))
                selectLane(base, index) { lane in self.copy(lane, to: output.first) }
                return output
            }
            return try invoke("subscript", base.type, base, nil, args, context: context, at: id)
        default: throw error(id, "expected a call")
        }
    }

    private func rawEnum(_ type: ValueType, _ names: [String], _ input: Value, at id: NodeID) throws -> Value {
        let result = zero(.optional(type))
        for (tag, name) in names.enumerated() {
            let mark = temporaries.count
            let key = try stringValue(name, at: id)
            stringCall(.equal, input, key)
            let matched = scalar(.bool)
            _ = endOperands(mark, preserving: .void)
            body.code += [.get(matched.first), .branch, .literal(.bool, 1), .set(result.first),
                          .literal(.i32, UInt64(tag)), .set(result.first + 1), .alternate]
        }
        for _ in names { body.code.append(.end) }
        return result
    }

    // Check labels before evaluating any arguments. An initializer in
    // an extension can coexist with the synthesized memberwise one.
    private func matchesMembers(_ fields: [Field], _ args: [Argument]) -> Bool {
        var remaining = args[...]
        for field in fields {
            if field.takesArgument(remaining.first?.label) { remaining = remaining.dropFirst() }
            else if field.memberDefault == nil { return false }
        }
        return remaining.isEmpty
    }

    private func construct(_ type: ValueType, _ args: [Argument], at id: NodeID) throws -> Value {
        if let names = index.stringRawValues[type], args.count == 1, args[0].label == "rawValue" {
            guard index.runtime && names.count <= 64 else {
                throw error(id, "raw initializer requires FTLSRuntime and up to 64 String cases")
            }
            let input = try require(args[0].value, .string)
            return try rawEnum(type, names, input, at: id)
        }
        if let layout = index.layouts[type], layout.memberwise, matchesMembers(layout.fields, args) {
            // A let with a stored value is not an initializer parameter.
            // A var with a default can be skipped between required labels.
            var remaining = args[...]
            let result = allocate(type)
            for field in layout.fields {
                let destination = project(result, field)
                if let arg = remaining.first, arg.label == field.name {
                    guard visibleField(field.name, in: type) != nil else {
                        throw error(id, "inaccessible memberwise initializer")
                    }
                    initializeResult(destination, from: try require(arg.value, field.type))
                    remaining = remaining.dropFirst()
                    continue
                }
                switch field.memberDefault {
                case .absent:
                    for i in destination.slots { body.code += [.literal(body.locals[i], 0), .set(i)] }
                case .scalar(let scalar, let bits):
                    if case .optional = field.type { body.code += [.literal(.bool, 1), .set(destination.first)] }
                    body.code += [.literal(scalar, bits), .set(destination.first + destination.count - 1)]
                case nil:
                    throw error(id, "expected argument '\(field.name)' in declaration order")
                }
            }
            return index.managed(type) ? try acceptOwned(result, at: id) : result
        }
        return try invoke("init", type, nil, nil, args, context: nil, at: id)
    }

    private func vector(_ n: Int, _ element: Scalar?, _ args: [Argument], at id: NodeID) throws -> Value {
        if args.isEmpty, let element { return zero(.vector(n, element)) }
        if args.count == 1 && args[0].label == "repeating" {
            let seed = try expr(args[0].value, expected: element.map(ValueType.scalar))
            guard case .scalar(let s) = seed.type, s.integer || s.floating, element == nil || s == element else {
                throw error(id, "expected a matching SIMD scalar")
            }
            let result = allocate(.vector(n, s))
            for i in result.slots { copy(seed, to: i) }
            return result
        }
        var components: [Value] = []
        var scalar = element
        var width = 0
        for arg in args {
            let part = try expr(arg.value, expected: scalar.map(ValueType.scalar))
            guard arg.label == "_", let s = part.type.element, s.integer || s.floating,
                  scalar == nil || scalar == s else { throw error(id, "incompatible SIMD components") }
            scalar = s
            width += part.count
            components.append(part)
        }
        guard width == n, let scalar else { throw error(id, "expected \(n) SIMD lanes") }
        let result = allocate(.vector(n, scalar))
        var next = result.first
        for value in components {
            copy(value, to: next)
            next += value.count
        }
        return result
    }

    /// Rank a bounded set of concrete signatures before emitting any
    /// argument code. Unknown expressions remain tied. Never break a tie
    /// using declaration order, and recheck the winner when lowering.
    private func conversionCost(_ node: NodeID, to type: ValueType) -> Int? {
        if let known = hint(node) {
            if known == type { return 0 }
            return known == type.payload ? 1 : nil
        }
        let payload = type.payload
        let inject = payload == type ? 0 : 1
        let name = tree.text(node)
        switch tree[node].kind {
        case .reference where name == "nil": return inject == 1 ? 0 : nil
        case .string:
            if payload == .string { return inject }
            return payload == .scalar(.unicode) ? inject + 2 : nil
        case .member where tree.children(node).isEmpty:
            guard let cases = index.cases[payload] else { return 0 }
            return cases.contains(name) ? inject : nil
        case .integer, .floating, .prefix:
            let negative = tree[node].kind == .prefix
            if negative && name != "-" { return 0 }
            let value = negative ? tree.children(node).first! : node
            let kind = tree[value].kind
            guard kind == .integer || kind == .floating else { return 0 }
            guard case .scalar(let scalar) = payload,
                  (try? tree.literal(value, scalar, negative: negative, target: index.target)) != nil else { return nil }
            let preferred = kind == .integer ? intType : .scalar(.f64)
            return inject + (payload == preferred ? 0 : 2)
        default: return 0
        }
    }

    /// Resolve labels and concrete types without evaluating an argument more
    /// than once. Prefer the candidate using the fewest default arguments.
    private func invoke(_ name: String, _ owner: ValueType?, _ base: Value?, _ location: Place?,
                        _ args: [Argument], context: ValueType?, at id: NodeID) throws -> Value {
        let candidates = index.overloads[name] ?? []
        var matches: [(Int, [NodeID?])] = []
        var bestPenalty = Int.max
        let searching = configuration.typeChecking == .compatible && candidates.count > 1
        for slot in candidates {
            let fn = index.functions[slot]
            guard !fn.function.isThrowing || (trying && !fn.initializer), fn.owner == owner, visible(fn), (fn.receiver == nil) == (base == nil),
                  fn.function.kind != .getter, fn.function.kind != .typeGetter else { continue }
            var penalty = 0
            if searching {
                guard alternatives < configuration.inferenceLimit else {
                    throw error(id, "inference limit reached for '\(name)'. Split the expression or use distinct labels")
                }
                alternatives += 1
                if let context, fn.result != context {
                    guard fn.result == context.payload else { continue }
                    penalty += 1
                }
            }
            var next = 0
            var bindings: [NodeID?] = []
            for parameter in fn.parameters {
                if next < args.count, args[next].label == parameter.label {
                    let value = args[next].value
                    if searching {
                        guard let cost = conversionCost(value, to: parameter.type) else { break }
                        penalty += cost
                    } else if candidates.count > 1, let type = hint(value),
                              type != parameter.type && type != parameter.type.payload { break }
                    bindings.append(value)
                    next += 1
                } else if parameter.defaultValue != nil { bindings.append(nil) }
                else { break }
            }
            if next == args.count && bindings.count == fn.parameters.count, penalty <= bestPenalty {
                if penalty < bestPenalty {
                    matches.removeAll(keepingCapacity: true)
                    bestPenalty = penalty
                }
                matches.append((slot, bindings))
            }
        }
        guard let best = matches.map({ $0.1.count }).min() else {
            if !trying, candidates.contains(where: {
                let fn = index.functions[$0]
                return fn.function.isThrowing && !fn.initializer && fn.owner == owner && visible(fn)
            }) { throw error(id, "call to throwing function '\(name)' requires try") }
            throw error(id, "no matching '\(name)'")
        }
        matches.removeAll { $0.1.count != best }
        guard matches.count == 1 else { throw error(id, "ambiguous call to '\(name)'") }
        let (slot, bindings) = matches[0]
        let fn = index.functions[slot]
        if fn.mutates && (location?.mutable != true || localName != nil) {
            throw error(id, "mutating method requires mutable storage")
        }
        var inputs: [Value] = []
        for (parameter, node) in zip(fn.parameters, bindings) {
            if let node {
                inputs.append(try require(node, parameter.type))
            } else {
                inputs.append(try defaultArgument(fn, parameter, at: id))
            }
        }
        // A value receiver is evaluated before the arguments. A mutating
        // receiver begins its inout access after evaluating them.
        let receiver = fn.mutates ? location?.value : base
        return try emitCall(slot, receiver, inputs, writeback: location?.value, at: id)
    }

    func defaultArgument(_ callee: Callable, _ p: Parameter, at id: NodeID) throws -> Value {
        func isLiteral(_ node: NodeID) -> Bool {
            switch callee.tree[node].kind {
            case .boolean, .floating, .integer: true
            case .string: !callee.tree.text(node).utf8.contains(92)
            case .reference: callee.tree.text(node) == "nil"
            case .member:
                callee.tree.children(node).isEmpty &&
                    (index.cases[p.type] != nil || callee.tree.text(node) == "zero" && p.type.payload.element != nil)
            case .dictionary: p.type.name == "[String:String]" && callee.tree.children(node).isEmpty
            case .array, .prefix: callee.tree.children(node).allSatisfy(isLiteral)
            default: false
            }
        }
        if !inDefault, let node = p.defaultValue, callee.tree[node].kind == .member,
           let owner = callee.owner, let key = index.wordRecords[owner.name]?.integerDefault,
           callee.tree.text(node) == key, let base = callee.tree.children(node).first,
           callee.tree[base].kind == .reference, callee.tree.text(base) == "Self",
           let slot = getter(key, owner: owner, static: true), index.functions[slot].result == p.type {
            return try emitCall(slot, nil, [], at: id)
        }
        if !inDefault, callee.initializer, let owner = callee.owner,
           let record = index.wordRecords[owner.name], let defaults = record.storedArguments,
           let node = p.defaultValue, callee.tree[node].kind == .member,
           let position = callee.parameters.firstIndex(where: { $0.defaultValue == node }),
           record.parameters.indices.contains(position), let key = defaults[record.parameters[position]],
           callee.tree.text(node) == key, let base = callee.tree.children(node).first,
           callee.tree[base].kind == .reference, ["Self", owner.name].contains(callee.tree.text(base)),
           let slot = getter(key, owner: owner, static: true), index.functions[slot].result == p.type {
            return try emitCall(slot, nil, [], at: id)
        }
        let stringArray = p.defaultValue.map { node in
            p.type.name == "[String]" && callee.tree[node].kind == .array &&
                callee.tree.children(node).allSatisfy { callee.tree[$0].kind == .string }
        } ?? false
        guard !inDefault, let node = p.defaultValue, isLiteral(node) || stringArray else {
            throw error(id, "expected a literal default argument")
        }
        // Defaults are resolved in the declaring file without caller locals.
        let previous = (tree, scopes, receiver)
        defer { (tree, scopes, receiver) = previous; inDefault = false }
        inDefault = true
        tree = callee.tree
        scopes = [[:]]
        receiver = nil
        // Literal strings and empty collections cannot capture caller
        // state. Register its owned buffer on the normal cleanup stack.
        if tree[node].kind == .string || stringArray || ([.array, .dictionary].contains(tree[node].kind) && tree.children(node).isEmpty) { inDefault = false }
        return try require(node, p.type)
    }

    func emitCall(_ slot: Int, _ base: Value?, _ inputs: [Value], writeback: Value? = nil,
                  at id: NodeID) throws -> Value {
        let callee = index.functions[slot]
        guard visible(callee) else { throw error(id, "inaccessible member") }
        if callee.function.kind == .finalMethod, let entry = index.classes[callee.function.owner] {
            try checkIsolation(entry, at: id)
        }
        guard callee.receiver == base?.type,
              inputs.elementsEqual(callee.parameters, by: { $0.type == $1.type }),
              !callee.mutates || writeback?.type == callee.receiver else {
            throw error(id, "invalid operands for '\(callee.function.name)'")
        }
        if let base, !callee.directStringMethod { push(base) }
        for value in inputs { push(value) }
        if let base, callee.directStringMethod { push(base) }
        body.code.append(.call(slot))
        let result = allocate(callee.result)
        if callee.function.isThrowing && !callee.initializer { return try throwingResult(result, at: id) }
        pop(result)
        if callee.mutates { pop(writeback!) }
        if index.managed(result.type) { return try acceptOwned(result, at: id) }
        return result
    }

    private func throwingResult(_ result: Value, at id: NodeID) throws -> Value {
        guard trying, info.synchronousThrows else { throw error(id, "throwing function requires try") }
        let failure = allocate(.scalar(.nativeUInt))
        pop(failure)
        pop(result)
        body.code += [.get(failure.first), .literal(.nativeUInt, 0), .binary(.ne, .nativeUInt), .branch]
        propagate(failure)
        body.code.append(.end)
        return try acceptOwned(result, at: id)
    }

    private var intType: ValueType { .scalar(index.integer) }

    /// Lower a dynamic lane to bounded branches. No unchecked host indexing
    /// and no need for a Wasm linear memory or an address-taken local.
    private func selectLane(_ vector: Value, _ index: Value, perform: (Value) -> Void) {
        let s = body.locals[index.first]
        for i in 0..<vector.count {
            body.code += [.get(index.first), .literal(s, UInt64(i)), .binary(.eq, s), .branch]
            perform(Value(type: .scalar(body.locals[vector.first]), first: vector.first + i, count: 1))
            body.code.append(.alternate)
        }
        body.code.append(.unreachable)
        for _ in vector.slots { body.code.append(.end) }
    }

    func vectorWrite(_ lhs: NodeID, _ op: String, _ rhs: NodeID) throws {
        let parts = tree.children(lhs)
        guard op == "=", parts.count == 2, let place = place(parts.first!), place.mutable,
              case .vector(_, let s) = place.value.type else { throw error(lhs, "expected writable SIMD lane") }
        try checkRead(place.value, at: lhs)
        let index = try require(parts.last!, intType)
        let newValue = try require(rhs, .scalar(s))
        selectLane(place.value, index) { lane in self.copy(newValue, to: lane.first) }
    }
}
