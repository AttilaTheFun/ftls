import FTLSCore

/// Every value occupies a contiguous range of scalar locals. A projection
/// borrows a subrange. A binding or a call makes a value copy.
struct Value: Sendable {
    let type: ValueType
    let first: Int
    let count: Int
    var slots: Range<Int> { first..<(first + count) }
    static let void = Value(type: .void, first: 0, count: 0)
}

struct Place {
    let value: Value
    let mutable: Bool
    // An immutable property can still change when its entire parent is replaced.
    var replaceable = false

    func projecting(_ value: Value, _ field: Field) -> Place {
        Place(value: value, mutable: mutable && field.mutable, replaceable: replaceable || mutable)
    }
}

/// Check one function against a complete module index. This path is used for
/// modules with aggregates or overloads. The common numeric path can emit
/// directly to the evaluation stack without materializing temporaries.
final class ValueChecker {
    let index: ValueIndex
    let info: Callable
    let configuration: Configuration
    var tree: FileTree
    var body = Body()
    var scopes: [[String: Place]] = [[:]]
    var receiver: Place?
    var witnessContext: Int?
    var chainInput: Value?
    // A host-supplied projection can have a scalar value without a
    // materialized aggregate (for example a viewport's width).
    var boundProjections: [NodeID: Value] = [:]
    var initialized: Set<Int> = []
    var possiblyInitialized: Set<Int> = []
    var depth = 0
    var alternatives = 0
    // Range loops advance on both ordinary and explicit back edges.
    // A while loop has no increment. The innermost loop owns the jump.
    private var loopSteps: [(step: [Instruction], mark: Int, breaks: Bool)] = []
    var owners: [Value] = []
    var temporaries: [Value] = []
    var trying = false
    var discardedExpression: NodeID?
    // Immutable induction slots with nonnegative literal bounds.
    var loopMaximum: [Int: UInt64] = [:]
    var switchLoopDepth: Int?
    var loopDepth: Int { loopSteps.count }
    var inDefault = false
    var delayed: Set<Int> = []
    var terminalDelegation: NodeID?
    var localProcedure = false
    var localName: String?
    var localExpression = false
    var forbiddenCaptures: Set<Int> = []
    var localArrayReads: Set<Int> = []
    // Track storage identity, independent of lexical shadowing in predicates.
    var predicateInputs: [Int] = []
    var removingFrom: Int?
    var localFunctions: [String: LocalFunction] = [:]

    init(_ index: ValueIndex, _ slot: Int, _ configuration: Configuration) {
        self.index = index
        self.info = index.functions[slot]
        self.configuration = configuration
        self.tree = info.tree
    }

    func error(_ id: NodeID, _ message: String) -> CompilerDiagnostic {
        tree.file.error(Int(tree[id].offset), message)
    }

    func resolve(_ name: String) -> ValueType? { index.resolve(name, owner: info.owner, file: tree.file.name) }

    /// An isolated class gives its instance methods the main actor. A
    /// synchronous caller cannot hop there. The same module may still
    /// read immutable Sendable storage without entering the actor.
    func checkIsolation(_ entry: ValueIndex.ClassEntry, reading field: ValueIndex.ClassEntry.Field? = nil,
                        at id: NodeID) throws {
        guard entry.item.mainActor == true else { return }
        if inMainActorMethod { return }
        if let field, entry.local, field.setter == nil,
           field.type == "Int" || index.classes[field.type]?.item.mainActor == true { return }
        throw error(id, "access to '\(entry.item.name)' requires a @MainActor context")
    }

    var inMainActorMethod: Bool {
        info.function.kind == .finalMethod && index.classes[info.function.owner]?.item.mainActor == true &&
            localName == nil && !inDefault
    }

    func allocate(_ type: ValueType) -> Value {
        let first = body.locals.count
        let lanes = index.lanes(type)
        body.locals += lanes
        return Value(type: type, first: first, count: lanes.count)
    }

    func project(_ value: Value, _ field: Field) -> Value {
        Value(type: field.type, first: value.first + field.first, count: index.lanes(field.type).count)
    }

    func push(_ value: Value) {
        for i in value.slots { body.code.append(.get(i)) }
    }

    func pop(_ value: Value) {
        for i in value.slots.reversed() { body.code.append(.set(i)) }
    }

    func copy(_ from: Value, to first: Int) {
        if from.first == first { return }
        for i in 0..<from.count {
            body.code.append(.get(from.first + i))
            body.code.append(.set(first + i))
        }
    }

    func snapshot(_ value: Value) -> Value {
        let result = allocate(value.type)
        copy(value, to: result.first)
        return result
    }

    func bind(_ id: NodeID, _ value: Value, mutable: Bool) throws {
        let name = tree.text(id)
        let i = scopes.count - 1
        guard scopes[i][name] == nil, name != "self" else { throw error(id, "duplicate binding '\(name)'") }
        scopes[i][name] = Place(value: value, mutable: mutable)
    }

    func permits(_ restriction: FileTree.Restriction?, file: String, owner: String) -> Bool {
        guard let restriction else { return true }
        guard file == tree.file.name else { return false }
        let context = info.function.owner
        return restriction == .file || context == owner || context.hasPrefix(owner + ".")
    }

    func visible(_ callee: Callable) -> Bool {
        let fn = callee.function
        return permits(callee.tree.restrictions[fn.offset], file: callee.tree.file.name, owner: fn.owner)
    }

    func visibleField(_ name: String, in type: ValueType) -> Field? {
        guard let field = index.field(name, in: type) else { return nil }
        guard let restriction = field.restriction else { return field }
        guard let (source, record) = index.records[type.name],
              permits(restriction, file: source.file.name, owner: record.name) else { return nil }
        return field
    }

    func local(_ name: String) -> Place? {
        for scope in scopes.reversed() {
            if let place = scope[name] { return place }
        }
        if name == "self" { return receiver }
        if let receiver, let field = visibleField(name, in: receiver.value.type) {
            return receiver.projecting(project(receiver.value, field), field)
        }
        return nil
    }

    func place(_ id: NodeID) -> Place? {
        let name = tree.text(id)
        if tree[id].kind == .reference { return local(name) }
        if tree[id].kind == .member, let base = tree.children(id).first,
           let parent = place(base), let field = visibleField(name, in: parent.value.type) {
            return parent.projecting(project(parent.value, field), field)
        }
        return nil
    }

    func checkRead(_ value: Value, at id: NodeID) throws {
        if case .inlineArray = value.type {
            if removingFrom == value.first {
                throw error(id, "overlapping access to array in removeAll predicate")
            }
            if localName != nil { localArrayReads.insert(value.first) }
        } else if !forbiddenCaptures.isDisjoint(with: value.slots) {
            throw error(id, "local functions cannot capture mutable variables")
        }
        if !delayed.isDisjoint(with: value.slots), !initialized.isSuperset(of: value.slots) {
            throw error(id, "read before initialization")
        }
        if info.initializer, let root = receiver?.value, root.slots.contains(value.first),
           !initialized.isSuperset(of: value.slots) {
            throw error(id, "read before initialization")
        }
    }

    func read(_ place: Place, at id: NodeID) throws -> Value {
        try checkRead(place.value, at: id)
        // A later argument may replace the original owner before use.
        guard place.mutable || place.replaceable else { return place.value }
        if index.managed(place.value.type) { return try acceptOwned(ownedCopy(place.value), at: id) }
        return snapshot(place.value)
    }

    func check() throws -> Body {
        let fn = info.function
        if let forward = info.forward { return Body(forward: forward) }
        if let plan = info.importedPredicate {
            return try plan.lower(tree, function: fn, imports: index.functions.count)
        }
        if let plan = info.installer {
            // The entry borrows each argument. A class existential or String
            // uses two ordinary words, which can straddle x7 and the stack.
            // An opaque existential uses one indirect argument.
            var result = Body(locals: Array(repeating: .nativeUInt, count: info.parameters.count))
            var word = 0
            for (input, write) in zip(plan.declaration.inputs, plan.writes) {
                result.code.append(.get(word))
                if write.indirect {
                    result.code.append(.literal(.bool, input.inject ? 1 : 0))
                } else {
                    word += 1
                    result.code.append(.get(word))
                }
                result.code.append(.call(index.functions.count + write.setter))
                word += 1
            }
            result.code.append(.exit)
            return result
        }
        if let (slot, layout) = info.borrowedGetter {
            let locals = layout.parameters
            return Body(locals: locals, code: locals.indices.map(Instruction.get) + [.witnessBool(slot, layout), .exit])
        }
        if tree.viewBodies || tree.liveView?.body == fn.body {
            // The snapshot body has already been checked in ValueIndex.
            // Its variable-length result is emitted by the Wasm snapshot writer.
            if index.snapshot != nil { return Body() }
            if let plan = index.sharedPlan {
                return Body(code: [.literal(.uint, UInt64(plan.count)), .exit])
            }
            var view = ViewBody(tree: tree, index: index)
            return try view.lower(fn.body)
        }
        // Check defaults even when no call site uses them. Discard the
        // validation instructions before assigning the parameter slots.
        for parameter in info.parameters where parameter.defaultValue != nil {
            _ = try defaultArgument(info, parameter, at: fn.body)
            temporaries.removeAll(keepingCapacity: true)
            body = Body()
        }
        if let owner = info.receiver, !info.directStringMethod {
            receiver = Place(value: allocate(owner), mutable: info.mutates)
        }
        for (id, parameter) in zip(fn.parameters, info.parameters) {
            if fn.isThrowing && info.initializer {
                // The throwing entry consumes Decoder and passes the decoded
                // String into this body. Accept exactly that first binding.
                let nodes = tree.children(fn.body)
                guard let letID = nodes.first, tree[letID].kind == .constant,
                      let rhs = tree.children(letID).last, tree[rhs].kind == .tryExpr, tree.text(rhs).isEmpty,
                      let call = tree.children(rhs).first, tree[call].kind == .invoke, tree.children(call).count == 2,
                      let type = tree.children(call).last, tree[type].kind == .member, tree.text(type) == "self",
                      let string = tree.children(type).first, tree.text(string) == "String",
                      let decode = tree.children(call).first, tree.text(decode) == "decode",
                      let container = tree.children(decode).first, tree[container].kind == .invoke,
                      tree.children(container).count == 1, let getter = tree.children(container).first,
                      tree.text(getter) == "singleValueContainer", let decoder = tree.children(getter).first,
                      tree[decoder].kind == .reference, tree.text(decoder) == tree.text(id),
                      let annotation = tree.children(letID).first, ["", "String"].contains(tree.text(annotation))
                else { throw error(id, "expected single value String decoding as the first statement") }
                try bind(letID, allocate(.string), mutable: false)
            } else {
                let input = allocate(parameter.type)
                if case .inlineArray = input.type {
                    body.code += [.get(input.first), .literal(index.integer, 0), .binary(.lt, index.integer),
                                  .branch, .unreachable, .end,
                                  .get(input.first), .literal(index.integer, UInt64(ValueIndex.arrayCapacity)),
                                  .binary(.gt, index.integer), .branch, .unreachable, .end]
                }
                try bind(id, input, mutable: false)
            }
        }
        if info.directStringMethod { receiver = Place(value: allocate(.string), mutable: false) }
        if info.owner == .fixedInteger || info.stringExtension != nil || info.errorRequirement != nil {
            witnessContext = body.locals.count
            body.locals += [.nativeUInt, .nativeUInt] // Self metadata and witness table
        }
        if info.initializer {
            let storage = allocate(info.result.payload)
            try initializeDefaults(storage)
            receiver = Place(value: storage, mutable: true)
        }
        let returns = try statements(fn.body)
        if !returns {
            if info.initializer || info.result == .void {
                try finish(nil, at: fn.body)
            } else {
                throw error(fn.body, "missing return in '\(fn.name)'")
            }
        }
        if info.result != .void || info.mutates { body.code.append(.unreachable) }
        return body
    }

    /// A property initializer belongs to the declaring type's file, even
    /// when an extension supplies the constructor. It cannot see parameters
    /// or a partially initialized self. Accept literal trees and empty
    /// argument lists for the field type's own initializer.
    private func initializeDefaults(_ storage: Value) throws {
        guard let layout = index.layouts[storage.type] else { return }
        // Swift gives mutable optional properties without an explicit
        // initializer a nil value. A delegating initializer instead takes
        // the whole initialized value from its self.init call.
        func delegates(_ node: NodeID) -> Bool {
            if tree[node].kind == .member, tree.text(node) == "init",
               let base = tree.children(node).first, tree.text(base) == "self" { return true }
            return tree.children(node).contains(where: delegates)
        }
        if delegates(info.function.body) { return }
        for field in layout.fields where field.mutable && field.type != field.type.payload &&
            !layout.defaults.contains(where: { $0.field.first == field.first }) {
            let value = project(storage, field)
            for i in value.slots { body.code += [.literal(body.locals[i], 0), .set(i)] }
            initialized.formUnion(value.slots)
            possiblyInitialized.formUnion(value.slots)
        }
        guard !layout.defaults.isEmpty,
              let (declaration, _) = index.records[storage.type.name] else { return }
        let saved = (tree, scopes)
        defer { (tree, scopes) = saved }
        tree = declaration
        scopes = [[:]]
        func literal(_ id: NodeID) -> Bool {
            switch tree[id].kind {
            case .boolean, .integer, .floating: true
            case .string: !tree.text(id).utf8.contains(92)
            case .reference: tree.text(id) == "nil"
            case .array, .prefix: tree.children(id).allSatisfy(literal)
            default: false
            }
        }
        for (field, node) in layout.defaults {
            let constructor = tree[node].kind == .call && tree.children(node).isEmpty &&
                field.type == index.resolve(tree.text(node), owner: storage.type) &&
                index.records[field.type.name] != nil
            guard literal(node) || constructor else { throw error(node, "expected a literal or a call to the field type with no arguments") }
            let value = project(storage, field)
            let mark = temporaries.count
            initializeResult(value, from: try require(node, field.type))
            _ = endOperands(mark, preserving: .void)
            initialized.formUnion(value.slots)
            possiblyInitialized.formUnion(value.slots)
        }
    }

    /// A failed initialization transfers no fields to the caller. A path
    /// with unresolved ownership would require dynamic initialization bits.
    func failInitializer(at location: NodeID) throws {
        guard info.initializer, case .optional = info.result, let storage = receiver?.value else {
            throw error(location, "nil requires a failable initializer")
        }
        if initialized.isSuperset(of: storage.slots) { manage(storage, copy: false) }
        else {
            guard possiblyInitialized.intersection(storage.slots).isSubset(of: initialized) else {
                throw error(location, "cannot unwind conditionally initialized storage")
            }
            for field in index.layouts[storage.type]!.fields.reversed() {
                let target = project(storage, field)
                if initialized.isSuperset(of: target.slots) { manage(target, copy: false) }
            }
        }
        for value in temporaries.reversed() { manage(value, copy: false) }
        releaseOwners()
        push(zero(info.result))
        body.code.append(.exit)
    }

    func finish(_ id: NodeID?, at location: NodeID) throws {
        if info.initializer {
            if let id, tree[id].kind == .reference, tree.text(id) == "nil" {
                return try failInitializer(at: location)
            }
            guard id == nil, let value = receiver?.value, initialized.isSuperset(of: value.slots) else {
                throw error(location, "initializer must initialize every stored property")
            }
            if case .optional = info.result { body.code.append(.literal(.bool, 1)) }
            push(value)
        } else {
            let result: Value
            if let id { result = try require(id, info.result) }
            else if info.result == .void { result = .void }
            else { throw error(location, "expected return value") }
            if info.mutates { push(receiver!.value) }
            if index.managed(result.type), !consumeTemporary(result) { push(ownedCopy(result)) }
            else { push(result) }
        }
        releaseOwners()
        if info.synchronousThrows { body.code.append(.literal(.nativeUInt, 0)) }
        body.code.append(.exit)
    }

    private func arrayLoop(_ id: NodeID, _ sequence: NodeID, _ block: NodeID,
                           enumerated: (NodeID, NodeID)? = nil) throws {
        // Swift iteration uses a snapshot even if the body mutates the input.
        let mark = owners.count
        let temp = temporaries.count
        let source: Value
        var split: (offsets: Value, origin: Value)?
        if tree[sequence].kind == .member, ["utf8", "unicodeScalars"].contains(tree.text(sequence)) {
            source = try materializeArray(sequence, at: id)
        } else if let (input, separator) = try splitOperands(sequence) {
            if input.type == .substring {
                let offsets = allocate(.array(.int))
                let origin = snapshot(Value(type: .scalar(.nativeInt), first: input.first + 2, count: 1))
                stringCall(.splitSlices, input, separator)
                pop(offsets)
                owners.append(offsets)
                split = (offsets, origin)
            } else { stringCall(.splitStrings, input, separator) }
            let strings = allocate(.array(.string))
            pop(strings)
            source = try acceptOwned(strings, at: sequence)
        } else { source = try expr(sequence) }
        let array = try binding(source, at: id)
        _ = endOperands(temp, preserving: .void)
        defer { owners.removeLast(owners.count - mark) }
        let i = zero(.scalar(.nativeInt))
        switch array.type {
        case .splitParts: arrayCall(.string, .count, splitStrings(array))
        case .array(let element): arrayCall(element, .count, array)
        case .collection(_, false): cellCall(.countList, array)
        default: throw error(sequence, "expected an array for iteration")
        }
        let end = scalar(.nativeInt)
        body.code += [.loop, .get(i.first), .get(end.first), .binary(.lt, .nativeInt), .test]
        let step: [Instruction] = [.get(i.first), .literal(.nativeInt, 1), .binary(.wrapAdd, .nativeInt), .set(i.first)]
        loopSteps.append((step, owners.count, false))
        scopes.append([:])
        defer {
            scopes.removeLast()
            loopSteps.removeLast()
        }
        // Loop exits unwind to the mark just before the current item.
        // On fallthrough release that item here before the next read.
        let itemMark = owners.count
        let item: Value
        switch array.type {
        case .splitParts:
            item = try acceptOwned(splitItem(array, i), at: id)
        case .array(let element):
            arrayCall(element, .get, array, i)
            item = try arrayItem(element, at: id)
        case .collection(let name, false):
            item = try readCell(array, item: name, keyed: false, key: i, at: id)
        default: throw error(sequence, "unsupported element access")
        }
        var bound = index.managed(item.type) ? try binding(item, at: id) : item
        if let split {
            let slice = allocate(.substring)
            copy(bound, to: slice.first)
            arrayCall(.int, .get, split.offsets, i)
            body.code += [.get(split.origin.first), .binary(.add, .nativeInt), .set(slice.first + 2)]
            bound = slice
        }
        if let (offset, name) = enumerated {
            if tree.text(offset) != "_" { try bind(offset, snapshot(i), mutable: false) }
            if tree.text(name) != "_" { try bind(name, bound, mutable: false) }
        } else { try bind(id, bound, mutable: false) }
        // A delegation immediately followed by a bare return cannot run
        // twice. On the empty and exhausted paths self is still uninitialized.
        let items = tree.children(block)
        let outerDelegation = terminalDelegation
        let before = initialized
        let possible = possiblyInitialized
        if info.initializer, items.count >= 2, let exit = items.last,
           tree[exit].kind == .exit, tree.children(exit).isEmpty {
            terminalDelegation = items[items.endIndex - 2]
        }
        let exits = try statements(block)
        terminalDelegation = outerDelegation
        if info.initializer { initialized = before; possiblyInitialized = possible }
        if !exits { releaseOwners(from: itemMark) }
        owners.removeLast(owners.count - itemMark)
        body.code += step
        body.code.append(.repeatLoop)
        releaseOwners(from: mark)
    }

    private func rangeLoop(_ id: NodeID, _ range: NodeID, _ block: NodeID,
                           localResult: Value? = nil, earlyExit: Value? = nil) throws {
        if localResult != nil && tree[range].kind != .binary { throw error(range, "expected a local integer range") }
        if index.runtime, localResult == nil,
           tree[range].kind == .reference || tree[range].kind == .member ||
           tree[range].kind == .transform || tree[range].kind == .invoke ||
           tree[range].kind == .array || (tree[range].kind == .binary && tree.text(range) == "+") {
            return try arrayLoop(id, range, block)
        }
        let low: NodeID, high: NodeID, inclusive: Bool, descending: Bool
        let bounds = tree.children(range)
        let isStride = tree[range].kind == .call && tree.text(range) == "stride" && index.overloads["stride"] == nil &&
            local("stride") == nil && localFunctions["stride"] == nil && !index.imports.contains(where: { $0.name == "stride" })
        if isStride {
            let args = Array(bounds)
            guard args.count == 3, args.allSatisfy({ tree[$0].kind == .argument }),
                  tree.text(args[0]) == "from", ["to", "through"].contains(tree.text(args[1])),
                  tree.text(args[2]) == "by" else { throw error(range, "expected stride(from:to:by:) or through:") }
            low = tree.children(args[0]).first!
            high = tree.children(args[1]).first!
            inclusive = tree.text(args[1]) == "through"
            let by = tree.children(args[2]).first!
            descending = tree[by].kind == .prefix && tree.text(by) == "-"
            let magnitude = descending ? tree.children(by).first! : by
            guard tree[magnitude].kind == .integer, tree.text(magnitude) == "1" else {
                throw error(by, "stride supports a literal step of 1 or -1")
            }
        } else {
            guard tree[range].kind == .binary, ["..<", "..."].contains(tree.text(range)) else {
                throw error(range, "expected an integer range or unit stride")
            }
            low = bounds.first!
            high = bounds.last!
            inclusive = tree.text(range) == "..."
            descending = false
        }
        let lower = snapshot(try expr(low, expected: hint(high)))
        guard case .scalar(let s) = lower.type, s.integer else { throw error(range, "expected integer bounds") }
        let upper = snapshot(try require(high, lower.type))
        // Swift ranges trap when reversed. A stride going in the wrong
        // direction is empty. Freeze both bounds before binding the index.
        if !isStride {
            body.code += [.get(lower.first), .get(upper.first), .binary(.gt, s), .branch, .unreachable, .end]
        }
        let compare: Binary = descending ? (inclusive ? .ge : .gt) : (inclusive ? .le : .lt)
        body.code += [.loop, .get(lower.first), .get(upper.first), .binary(compare, s), .test]
        scopes.append([:])
        var step: [Instruction] = []
        if inclusive {
            // The terminal value may be .min or .max. This guard applies
            // equally to fallthrough and to the step taken on continue.
            step = [.get(lower.first), .get(upper.first), .binary(.eq, s), .branch, .breakLoop, .end]
        }
        step += [.get(lower.first), .literal(s, 1), .binary(descending ? .wrapSub : .wrapAdd, s), .set(lower.first)]
        loopSteps.append((step, owners.count, false))
        defer {
            scopes.removeLast()
            loopSteps.removeLast()
        }
        if configuration.optimize, tree[low].kind == .integer, tree[high].kind == .integer,
           let a = try? tree.literal(low, s, negative: false, target: index.target).1,
           let b = try? tree.literal(high, s, negative: false, target: index.target).1 {
            loopMaximum[lower.first] = descending ? a : (inclusive || b == 0 ? b : b - 1)
        }
        defer { loopMaximum[lower.first] = nil }
        try bind(id, lower, mutable: false)
        _ = try statements(block, localResult: localResult, earlyExit: earlyExit)
        body.code += step
        body.code.append(.repeatLoop)
    }

    /// Bindings become visible only to subsequent conditions and the
    /// success path. A skipped managed binding still needs a safe cleanup
    /// path. Give its hidden Optional storage a nil tag before testing.
    func conditions(_ nodes: ArraySlice<NodeID>) throws -> [String: Place] {
        let start = body.code.count
        var initial: [Instruction] = []
        scopes.append([:])
        defer { scopes.removeLast() }
        for (i, condition) in nodes.enumerated() {
            if i > 0 { body.code.append(.booleanBranch) }
            if tree[condition].kind == .caseBinding {
                let parts = tree.children(condition)
                let subject = try binding(expr(parts.last!), at: condition)
                let match = try caseMatch(parts.first!, subject: subject)
                if i > 0 && index.managed(subject.type) {
                    // A skipped condition owns no value. An impossible tag
                    // keeps all payload retain/release branches inactive.
                    initial += [.literal(.i32, UInt64(UInt32.max)), .set(subject.first)]
                }
                if let (name, payload) = match.binding { try bind(name, payload, mutable: false) }
                body.code += [.get(subject.first), .literal(.i32, UInt64(match.tag)), .binary(.eq, .i32)]
            } else if tree[condition].kind == .optionalBinding {
                let source = try expr(tree.children(condition).first!)
                guard case .optional(let payload) = source.type else {
                    throw error(condition, "conditional binding requires an Optional")
                }
                let value = try binding(source, at: condition)
                if i > 0 && index.managed(value.type) {
                    initial += [.literal(.bool, 0), .set(value.first)]
                }
                let unwrapped = Value(type: payload, first: value.first + 1, count: value.count - 1)
                try bind(condition, unwrapped, mutable: false)
                body.code.append(.get(value.first))
            } else { push(try require(condition, .bool)) }
        }
        for _ in nodes.dropFirst() { body.code += [.alternate, .literal(.bool, 0), .end] }
        if !initial.isEmpty { body.code.insert(contentsOf: initial, at: start) }
        return scopes.last!
    }

    func statements(_ block: NodeID, localResult: Value? = nil, earlyExit: Value? = nil, implicitResult: Bool = false) throws -> Bool {
        depth += 2
        defer { depth -= 2 }
        guard depth <= 64 else { throw error(block, "value block is too deeply nested") }
        let ownerMark = owners.count
        defer { owners.removeLast(owners.count - ownerMark) }
        let visible = localFunctions
        scopes.append([:])
        defer {
            scopes.removeLast()
            localFunctions = visible
        }
        let statements = tree.children(block).dropFirst(info.initializer && info.function.isThrowing && block == info.function.body ? 1 : 0)
        var returned = false
        var skippedResult = false
        for id in statements {
            let parts = tree.children(id)
            let first = parts.first
            if let localResult, tree[id].kind == .forRange, earlyExit == nil {
                // Keep local exits within the inlined template. A guard
                // returning from the range stores its result, breaks the
                // loop and skips evaluation of the final return.
                guard id == statements.dropLast().last, tree[statements.last!].kind == .exit else {
                    throw error(id, "a local range must precede the final return")
                }
                let flag = zero(.bool)
                try rangeLoop(id, first!, parts.last!, localResult: localResult, earlyExit: flag)
                body.code += [.get(flag.first), .not, .branch]
                skippedResult = true
                continue
            }
            if let localResult, let earlyExit, tree[id].kind == .guardStmt {
                let failure = tree.children(parts.last!)
                guard failure.count == 1, let exit = failure.first, tree[exit].kind == .exit,
                      let expression = tree.children(exit).first else {
                    throw error(id, "expected a single guard return in a local range")
                }
                let bindings = try conditions(parts.dropLast())
                body.code += [.not, .branch]
                copy(try require(expression, localResult.type), to: localResult.first)
                body.code += [.literal(.bool, 1), .set(earlyExit.first), .breakLoop, .end]
                for (name, bound) in bindings {
                    let top = scopes.count - 1
                    if let previous = scopes[top][name], previous.value.type != .optional(bound.value.type) {
                        throw error(id, "duplicate guard binding")
                    }
                    scopes[top][name] = bound
                }
                continue
            }
            if let localResult, index.standalone, statements.count == 1,
               tree[id].kind != .exit, localResult.type != .void, earlyExit == nil {
                copy(try require(id, localResult.type), to: localResult.first)
                return true
            }
            if let localResult, tree[id].kind == .exit {
                guard earlyExit == nil, id == statements.last, let first else {
                    throw error(id, "expected a final local function return")
                }
                copy(try require(first, localResult.type), to: localResult.first)
                if skippedResult { body.code.append(.end) }
                return true
            }
            if localResult != nil && ![Operation.variable, .constant, .assign].contains(tree[id].kind) {
                throw error(id, "unsupported local function statement")
            }
            switch tree[id].kind {
            case .destructure:
                guard configuration.typeChecking != .explicit else {
                    throw error(id, "tuple destructuring requires Fast")
                }
                if try bindTupleLiteral(parts.dropLast(), initializer: parts.last!) { break }
                let mark = temporaries.count
                let tuple = try expr(parts.last!)
                guard case .tuple(let types) = tuple.type, parts.count == types.count + 1 else {
                    throw error(id, "expected a matching tuple")
                }
                var offset = tuple.first
                for (element, name) in zip(types, parts.dropLast()) {
                    let width = index.lanes(element.type).count
                    if tree.text(name) != "_" {
                        let item = Value(type: element.type, first: offset, count: width)
                        try bind(name, binding(item, at: name), mutable: false)
                    }
                    offset += width
                }
                // The selected fields now own their copies. Drop the parent,
                // including any elements discarded by wildcard bindings.
                _ = endOperands(mark, preserving: .void)
            case .uninitialized:
                guard let type = resolve(tree.text(first!)), type != .void, !index.managed(type) else { throw error(id, "invalid local type") }
                let value = allocate(type)
                delayed.formUnion(value.slots)
                try bind(id, value, mutable: false)
            case .localFunction: try declareLocal(id)
            case .variable, .constant:
                let type = tree.text(first!)
                let value: Value
                if type.isEmpty {
                    guard configuration.typeChecking != .explicit else {
                        throw error(id, "Explicit requires a type annotation")
                    }
                    value = try expr(parts.last!)
                } else {
                    guard let t = resolve(type) else { throw error(id, "unknown type '\(type)'") }
                    value = try require(parts.last!, t)
                }
                guard value.type != .void else { throw error(id, "expected a non-Void initializer") }
                try bind(id, binding(value, at: id), mutable: tree[id].kind == .variable)
            case .assign:
                try assign(first!, tree.text(id), parts.last!)
            case .throwStmt:
                guard info.synchronousThrows, localName == nil, let first else {
                    throw error(id, "throw requires a supported throwing function")
                }
                let value = try require(first, .object("any Error"))
                let owned = consumeTemporary(value) ? value : ownedCopy(value)
                push(owned)
                body.code.append(.call(index.functions.count + index.willThrow))
                propagate(owned)
                returned = true
            case .exit:
                try finish(info.asyncForward?.argument ?? first, at: id)
                returned = true
            case .branch:
                let mark = owners.count
                let bindings: [String: Place]
                if tree[first!].kind == .conditions { bindings = try conditions(tree.children(first!)) }
                else { bindings = [:]; push(try require(first!, .bool)) }
                body.code.append(.branch)
                let before = initialized
                let possibleBefore = possiblyInitialized
                let valueBranch = (block == info.function.body || implicitResult) && statements.count == 1
                    && parts.count == 3 && info.result != .void && !info.initializer
                    && parts.dropFirst().allSatisfy { arm in
                        let items = tree.children(arm)
                        return items.count == 1 && tree[items.first!].kind != .exit
                    }
                scopes.append(bindings)
                let yes = try self.statements(parts[parts.startIndex + 1], implicitResult: valueBranch)
                scopes.removeLast()
                let afterYes = initialized
                let possibleAfterYes = possiblyInitialized
                initialized = before
                possiblyInitialized = possibleBefore
                var no = false
                if parts.count == 3 {
                    body.code.append(.alternate)
                    no = try self.statements(parts.last!, implicitResult: valueBranch)
                }
                if !yes {
                    initialized = no ? afterYes : initialized.intersection(afterYes)
                    possiblyInitialized = no ? possibleAfterYes : possiblyInitialized.union(possibleAfterYes)
                }
                returned = returned || (yes && no)
                body.code.append(.end)
                if !yes || !no { releaseOwners(from: mark) }
                owners.removeLast(owners.count - mark)
            case .guardStmt:
                let before = initialized
                let possibleBefore = possiblyInitialized
                let bindings = try conditions(parts.dropLast())
                body.code += [.not, .branch]
                guard try self.statements(parts.last!) else { throw error(id, "guard must exit") }
                for (name, bound) in bindings {
                    let top = scopes.count - 1
                    if let previous = scopes[top][name], previous.value.type != .optional(bound.value.type) {
                        throw error(id, "duplicate guard binding")
                    }
                    scopes[top][name] = bound
                }
                body.code.append(.end)
                initialized = before
                possiblyInitialized = possibleBefore
            case .breakStmt, .continueStmt:
                if tree[id].kind == .breakStmt && loopDepth == switchLoopDepth {
                    throw error(id, "conditional switch break is unsupported")
                }
                guard let loop = loopSteps.last else { throw error(id, "expected an enclosing loop") }
                releaseOwners(from: loop.mark)
                if tree[id].kind == .continueStmt {
                    body.code += loop.step
                    body.code.append(.continueLoop)
                } else {
                    loopSteps[loopSteps.count - 1].breaks = true
                    body.code.append(.breakLoop)
                }
                returned = true
            case .selection where (block != info.function.body && !implicitResult) || statements.count != 1 || info.result == .void || info.initializer,
                 .statementSwitch:
                let exits = try statementSwitch(id)
                returned = returned || exits
            case .tupleLoop:
                let nodes = Array(parts)
                if nodes.count == 4, tree[nodes[2]].kind == .array {
                    try literalPairs(nodes)
                    break
                }
                guard nodes.count == 4, tree[nodes[2]].kind == .invoke,
                      tree.children(nodes[2]).count == 1, let member = tree.children(nodes[2]).first,
                      tree[member].kind == .member, tree.text(member) == "enumerated",
                      let base = tree.children(member).first, index.runtime else {
                    throw error(id, "expected an enumerated Array")
                }
                try arrayLoop(id, base, nodes[3], enumerated: (nodes[0], nodes[1]))
            case .forRange: try rangeLoop(id, first!, parts.last!)
            case .loop:
                let mark = owners.count
                body.code.append(.loop)
                let bindings: [String: Place]
                if tree[first!].kind == .conditions {
                    bindings = try conditions(tree.children(first!))
                    if owners.count > mark {
                        // The loop test jumps past the body. Release any
                        // successfully bound prefix before a failed test.
                        let matched = scalar(.bool)
                        body.code += [.get(matched.first), .not, .branch]
                        releaseOwners(from: mark)
                        body.code += [.end, .get(matched.first)]
                    }
                } else { bindings = [:]; push(try require(first!, .bool)) }
                body.code.append(.test)
                loopSteps.append(([], mark, false))
                scopes.append(bindings)
                let exits = try self.statements(parts.last!)
                scopes.removeLast()
                let loop = loopSteps.removeLast()
                if !loop.breaks, tree[first!].kind == .boolean, tree.text(first!) == "true" {
                    returned = true
                }
                if !exits { releaseOwners(from: mark) }
                owners.removeLast(owners.count - mark)
                body.code.append(.repeatLoop)
            default:
                if (block == info.function.body || implicitResult) && statements.count == 1 &&
                   info.result != .void && !info.initializer {
                    try finish(id, at: id)
                    returned = true
                } else {
                    discardedExpression = id
                    _ = try expr(id)
                    discardedExpression = nil
                    _ = endOperands(0, preserving: .void)
                }
            }
            if body.locals.count > 40_000 || body.code.count > 500_000 {
                throw error(id, "function exceeds lowering limits")
            }
        }
        if !returned { releaseOwners(from: ownerMark) }
        return returned
    }

    // A small literal sequence of pairs can stay in locals. Capture every
    // element before running the loop body so mutations cannot change the
    // subsequent inputs. Keep control transfers out of the unrolled body.
    private func literalPairs(_ nodes: [NodeID]) throws {
        let items = tree.children(nodes[2])
        let names = nodes.prefix(2)
        guard (1...32).contains(items.count), names.allSatisfy({ tree.text($0) != "_" }) else {
            throw error(nodes[2], "expected 1...32 pairs with two named bindings")
        }
        var work = [nodes[3]]
        while let node = work.popLast() {
            switch tree[node].kind {
            case .continueStmt, .breakStmt, .exit, .tupleLoop:
                throw error(node, "unsupported control transfer in a literal pair loop")
            default: work.append(contentsOf: tree.children(node))
            }
        }
        let mark = owners.count
        var bindings: [[String: Place]] = []
        for item in items {
            scopes.append([:])
            guard tree[item].kind == .tuple, try bindTupleLiteral(names, initializer: item) else {
                throw error(item, "expected a pair literal")
            }
            let scope = scopes.removeLast()
            if let first = bindings.first {
                for (name, place) in scope where first[name]?.value.type != place.value.type {
                    throw error(item, "expected matching tuple element types")
                }
            }
            bindings.append(scope)
        }
        _ = endOperands(0, preserving: .void)
        loopSteps.append(([], owners.count, false))
        for scope in bindings {
            scopes.append(scope)
            _ = try statements(nodes[3])
            scopes.removeLast()
        }
        loopSteps.removeLast()
        releaseOwners(from: mark)
        owners.removeLast(owners.count - mark)
    }

    /// A destructured literal has no tuple ABI. Evaluate the selected arm
    /// once, from left to right. Each element gets its own result slots
    /// so an owned String can join the branches alongside a scalar.
    private func bindTupleLiteral(_ names: ArraySlice<NodeID>, initializer: NodeID) throws -> Bool {
        let arms = tree.children(initializer)
        let conditional = tree[initializer].kind == .conditional
        if conditional, arms.count != 3 { throw error(initializer, "invalid tuple conditional") }
        let first = conditional ? arms[arms.startIndex + 1] : initializer
        guard tree[first].kind == .tuple else { return false }
        let elements = tree.children(first)
        guard (2...32).contains(names.count), elements.count == names.count else {
            throw error(first, "expected a matching tuple literal")
        }
        if conditional {
            push(try require(arms.first!, .bool))
            body.code.append(.branch)
        }
        var results: [Value] = []
        for element in elements {
            let value = try expr(element)
            guard value.type != .void else { throw error(element, "expected a non-Void tuple element") }
            let result = allocate(value.type)
            initializeResult(result, from: value)
            results.append(result)
        }
        if conditional {
            let other = arms.last!
            guard tree[other].kind == .tuple, tree.children(other).count == names.count else {
                throw error(other, "expected matching tuple literals on both branches")
            }
            body.code.append(.alternate)
            for (result, element) in zip(results, tree.children(other)) {
                initializeResult(result, from: try require(element, result.type))
            }
            body.code.append(.end)
        }
        // Bind only after both arms have resolved names in the outer scope.
        for (name, result) in zip(names, results) {
            if tree.text(name) == "_" {
                manage(result, copy: false)
            } else {
                if index.managed(result.type) { owners.append(result) }
                try bind(name, result, mutable: false)
            }
        }
        return true
    }

    func presenceStorage(_ name: String, on receiver: Value) -> Value? {
        guard let record = index.wordRecords[receiver.type.name],
              let flag = record.presenceFlag, flag.name == name,
              let field = index.field(record.fields[flag.index], in: receiver.type) else { return nil }
        return project(receiver, field)
    }

    private func textSetter(_ base: NodeID, name: String) throws -> Int? {
        if let owner = staticBase(base) {
            return index.textForwards.first(where: {
                $0.item.enumOwner == owner.name && $0.item.name == name
            }).map { $0.getter + 1 }
        }
        guard let (qualified, module) = importedMethod(base, name: name) else { return nil }
        let entries = index.imports.filter {
            $0.storedGetter && $0.name == qualified && (module == nil || module == $0.module) && $0.visible(in: tree)
        }
        guard entries.count <= 1 else { throw error(base, "ambiguous property assignment") }
        return entries.first?.textSetter
    }

    func assign(_ lhs: NodeID, _ op: String, _ rhs: NodeID) throws {
        let implicit = receiver != nil && tree[lhs].kind == .reference
            && local(tree.text(lhs)) == nil && index.classes[info.function.owner]?.fields[tree.text(lhs)] != nil
        let base = tree.children(lhs).first
        if let base, tree[lhs].kind == .member, let setter = try textSetter(base, name: tree.text(lhs)) {
            guard op == "=", inMainActorMethod else {
                throw error(lhs, "expected a direct property assignment from a @MainActor context")
            }
            let mark = temporaries.count
            let value = try require(rhs, .optional(.string))
            push(consumeTemporary(value) ? value : ownedCopy(value))
            body.code.append(.call(index.functions.count + setter))
            _ = endOperands(mark, preserving: .void)
            return
        }
        let parent = implicit ? receiver?.value : base.flatMap { id in
            tree[lhs].kind == .member && tree[id].kind == .reference ? local(tree.text(id))?.value : nil
        }
        if let receiver = parent, case .object(let owner) = receiver.type {
            guard let entry = index.classes[owner], let field = entry.fields[tree.text(lhs)],
                  let type = resolve(field.type), let setter = field.setter else {
                throw error(lhs, "expected a mutable stored class property")
            }
            if entry.item.privateSetters?.contains(tree.text(lhs)) == true ||
                entry.item.privateFields?.contains(tree.text(lhs)) == true {
                guard entry.local, info.function.kind == .finalMethod, info.function.owner == owner else {
                    throw error(lhs, "setter for '\(tree.text(lhs))' is private to '\(owner)'")
                }
            }
            guard op == "=", localName == nil, !inDefault else {
                throw error(lhs, "only direct class property assignment is supported")
            }
            try checkIsolation(entry, at: lhs)
            try checkRead(receiver, at: base ?? lhs)
            let mark = temporaries.count
            let value = try require(rhs, type)
            // The setter consumes its operand even if it aliases the old field.
            let operand = index.managed(type) && !consumeTemporary(value) ? ownedCopy(value) : value
            if let name = entry.item.fields.first(where: { $0.name == tree.text(lhs) })?.optionalRecord {
                guard entry.local, type == .optional(.record(name)), field.type == name + "?",
                      index.wordRecords[name]?.stringPair == true else {
                    throw error(lhs, "expected a local stored optional record")
                }
                push(receiver)
                push(operand)
            } else if type.payload == .string {
                push(receiver)
                push(operand)
            } else {
                push(operand)
                push(receiver)
            }
            body.code.append(.call(index.functions.count + setter))
            _ = endOperands(mark, preserving: .void)
            return
        }
        if tree[lhs].kind == .reference, local(tree.text(lhs)) == nil, let receiver,
           let storage = presenceStorage(tree.text(lhs), on: receiver.value) {
            guard op == "=", receiver.mutable, !inDefault, localName == nil else {
                throw error(lhs, "expected mutable Boolean property")
            }
            try checkRead(receiver.value, at: lhs)
            let value = try require(rhs, .bool)
            body.code += [.get(value.first), .set(storage.first), .get(value.first), .set(storage.first + 1)]
            _ = endOperands(0, preserving: .void)
            return
        }
        if index.standalone, try inlineAssignment(lhs, op, rhs) { return }
        if tree[lhs].kind == .subscriptCall {
            let parts = tree.children(lhs)
            if parts.count == 2, let target = place(parts.first!), case .collection(let item, true) = target.value.type {
                guard op == "=", target.mutable, !inDefault, localName == nil || localProcedure else {
                    throw error(lhs, "expected mutable dictionary assignment")
                }
                try checkRead(target.value, at: lhs)
                let mark = temporaries.count
                // Evaluate subscript arguments before the RHS. Both may
                // change state, so load the current dictionary in storeCell.
                let key = try require(parts.last!, .string)
                let value = try require(rhs, item == "String" ? .string : .record(item))
                try storeCell(target.value, key: key, item: value, unique: false, at: lhs)
                _ = endOperands(mark, preserving: .void)
                return
            }
            if parts.count == 2, let target = place(parts.first!), target.value.type.isArray {
                try arrayWrite(target, parts.last!, op, rhs, at: lhs)
                return
            }
            try vectorWrite(lhs, op, rhs)
            return
        }
        guard let target = place(lhs) else { throw error(lhs, "expected stored property or local") }
        let value = target.value
        if localName != nil, index.managed(value.type) || !forbiddenCaptures.isDisjoint(with: value.slots) {
            throw error(lhs, "unsupported local capture assignment")
        }
        if delayed.contains(value.first) {
            guard localName == nil, tree[lhs].kind == .reference, op == "=", loopDepth == 0,
                  possiblyInitialized.isDisjoint(with: value.slots) else {
                throw error(lhs, "immutable binding may already be initialized")
            }
            copy(try require(rhs, value.type), to: value.first)
            initialized.formUnion(value.slots)
            possiblyInitialized.formUnion(value.slots)
            return
        }
        let root = receiver?.value
        let initializing = info.initializer && root?.slots.contains(value.first) == true
            && initialized.isDisjoint(with: value.slots)
        if initializing {
            let direct = tree[lhs].kind == .reference ||
                tree.children(lhs).first.map { tree[$0].kind == .reference && tree.text($0) == "self" } == true
            guard direct, op == "=", loopDepth == 0,
                  target.mutable || possiblyInitialized.isDisjoint(with: value.slots) else {
                throw error(lhs, "initialize the complete stored property before use")
            }
        } else {
            guard target.mutable else { throw error(lhs, "assignment requires mutable storage") }
            try checkRead(value, at: lhs)
        }
        let result: Value
        if op == "=" { result = try require(rhs, value.type) }
        else {
            // Swift evaluates the ordinary argument before beginning the
            // inout access. The right operand may itself mutate this storage.
            let right = try expr(rhs, expected: op == "<<=" || op == ">>=" ? nil : value.type)
            result = try binary(String(op.dropLast()), value, right, at: lhs)
            guard result.type == value.type else { throw error(lhs, "compound assignment type mismatch") }
        }
        if index.managed(value.type) {
            // Evaluate and retain first. The RHS can read the old value.
            let next = consumeTemporary(result) ? result : ownedCopy(result)
            if !initializing { manage(value, copy: false) }
            copy(next, to: value.first)
        } else { copy(result, to: value.first) }
        _ = endOperands(0, preserving: .void)
        if initializing {
            initialized.formUnion(value.slots)
            possiblyInitialized.formUnion(value.slots)
        }
    }
}
