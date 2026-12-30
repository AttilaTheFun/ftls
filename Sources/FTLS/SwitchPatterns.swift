import FTLSCore

extension ValueChecker {
    func asciiByte(_ id: NodeID) -> UInt64? {
        guard tree[id].kind == .string, let scalar = Self.scalarLiteral(tree.text(id)), scalar.isASCII else { return nil }
        return UInt64(scalar.value)
    }

    func validateByteRange(_ range: NodeID) throws {
        let limits = tree.children(range)
        if let low = try? byteConstant(limits.first!), let high = try? byteConstant(limits.last!), low > high {
            throw error(range, "reversed case range")
        }
    }

    private func byteConstant(_ id: NodeID) throws -> UInt64 {
        if tree[id].kind == .integer {
            return try tree.literal(id, .u8, negative: false, target: index.target).1
        }
        let args = tree.children(id)
        guard tree[id].kind == .call, tree.text(id) == "UInt8", local("UInt8") == nil,
              args.count == 1, let arg = args.first, tree[arg].kind == .argument, tree.text(arg) == "ascii",
              let literal = tree.children(arg).first, let byte = asciiByte(literal) else {
            throw error(id, "expected a byte literal or UInt8(ascii:)")
        }
        return byte
    }

    /// Emit ownership and equality code just once per shared storage
    /// range. Repeating a nested layout per tag can grow exponentially.
    func testTags(_ tags: [Int], of subject: Value) {
        for (index, tag) in tags.enumerated() {
            body.code += [.get(subject.first), .literal(.i32, UInt64(tag)), .binary(.eq, .i32)]
            if index > 0 { body.code.append(.binary(.bitOr, .bool)) }
        }
    }

    /// A case variable borrows from the subject snapshot. Only a
    /// successful tag comparison can make these slots visible.
    func caseMatch(_ pattern: NodeID, subject: Value) throws -> (tag: Int, binding: (NodeID, Value)?) {
        guard let tag = index.cases[subject.type]?.firstIndex(of: tree.text(pattern)) else {
            throw error(pattern, "unknown enum case")
        }
        if tree[pattern].kind == .member, tree.children(pattern).isEmpty { return (tag, nil) }
        guard tree[pattern].kind == .casePattern, let variable = tree.children(pattern).first,
              let field = index.payloads[subject.type]?[tag] else {
            throw error(pattern, "expected a case with an associated value")
        }
        if let label = tree.associatedLabels[pattern], label != index.payloadLabels[subject.type]?[tag] {
            throw error(pattern, "unexpected associated value label '\(label)'")
        }
        return (tag, tree.text(variable) == "_" ? nil : (variable, project(subject, field)))
    }

    /// Share pattern checking, short-circuit ordering and exhaustiveness
    /// between statement and value switches. Each arm emits its body once.
    func lowerSwitch(_ id: NodeID, armBody: (NodeID) throws -> Bool) throws -> Bool {
        let parts = tree.children(id)
        let first = parts.first
        let ownerMark = owners.count
        defer { owners.removeLast(owners.count - ownerMark) }
        let value: Value
        if let first, tree[first].kind == .tuple {
            let count = tree.children(first).count
            guard (2...8).contains(count) else { throw error(first, "expected two to eight Boolean elements") }
            let fields = Array(repeating: TupleElement(label: nil, type: .bool), count: count)
            value = try require(first, .tuple(fields))
        } else { value = try expr(first!) }
        let bound: Value
        if index.managed(value.type) { bound = try binding(value, at: id) }
        else if case .tuple = value.type {
            // A guard may change a captured variable before the next case.
            bound = snapshot(value)
        } else { bound = value }
        let subject = bound.type == .substring ? Value(type: .string, first: bound.first, count: 2) : bound
        let s: Scalar
        let casesOfType = index.cases[subject.type]
        var booleanCount = 0
        if case .tuple(let elements) = subject.type, (2...8).contains(elements.count),
           elements.allSatisfy({ $0.type == .bool }) {
            booleanCount = elements.count
            s = .bool
        } else if case .scalar(let scalar) = subject.type, scalar.integer || scalar == .unicode { s = scalar }
        else if case .optional(.scalar(let scalar)) = subject.type, scalar.integer || scalar == .unicode {
            s = scalar
        }
        else if casesOfType != nil || subject.type == .string { s = .i32 }
        else { throw error(id, "expected integer, Unicode scalar, String or enum switch") }
        var allExit = true
        let exhaustive = tree.text(id) == "exhaustive"
        if exhaustive && subject.type == .string { throw error(id, "String switch requires a default case") }
        let cases = parts.dropFirst().dropLast(exhaustive ? 0 : 1)
        guard cases.count <= 64 else { throw error(id, "expected at most 64 switch cases") }
        var seen: Set<String> = []
        var combinations: Set<Int> = []
        for arm in cases {
            let pair = tree.children(arm)
            // Each label after the first is evaluated only if every
            // earlier pattern in this case failed.
            let patterns = pair.dropLast()
            var capture: (NodeID, Value)?
            for (position, pattern) in patterns.enumerated() {
                let guarded = tree[pattern].kind == .guardedPattern
                let key = guarded ? tree.children(pattern).first! : pattern
                if position != 0 { body.code += [.booleanBranch, .literal(.bool, 1), .alternate] }
                if booleanCount > 0 {
                    let elements = tree.children(key)
                    guard tree[key].kind == .tuple, elements.count == booleanCount else {
                        throw error(key, "expected a matching tuple pattern")
                    }
                    var bits = 0
                    for (i, element) in elements.enumerated() {
                        guard tree[element].kind == .boolean else { throw error(element, "expected a Boolean literal pattern") }
                        let one = tree.text(element) == "true"
                        if one { bits |= 1 << i }
                        body.code += [.get(subject.first + i), .literal(.bool, one ? 1 : 0), .binary(.eq, .bool)]
                        if i != 0 { body.code.append(.binary(.bitAnd, .bool)) }
                    }
                    guard !combinations.contains(bits) else { throw error(key, "duplicate tuple pattern") }
                    if !guarded { combinations.insert(bits) }
                } else if casesOfType != nil {
                    let match = try caseMatch(key, subject: subject)
                    guard !seen.contains(tree.text(key)) else { throw error(key, "expected a distinct enum case") }
                    if !guarded { seen.insert(tree.text(key)) }
                    guard match.binding == nil || patterns.count == 1 else {
                        throw error(key, "a case binding requires a single pattern")
                    }
                    capture = match.binding
                    body.code += [.get(subject.first), .literal(.i32, UInt64(match.tag)), .binary(.eq, .i32)]
                } else if subject.type == .string {
                    guard tree[key].kind == .string else { throw error(key, "expected a String literal case") }
                    let mark = temporaries.count
                    let pattern = try require(key, .string)
                    stringCall(.equal, subject, pattern)
                    let match = scalar(.bool)
                    _ = endOperands(mark, preserving: .void)
                    push(match)
                } else if case .optional = subject.type {
                    let pattern = try require(key, subject.type)
                    push(try binary("==", subject, pattern, at: key))
                } else if tree[key].kind == .binary, ["...", "..<"].contains(tree.text(key)) {
                    if s == .u8 { try validateByteRange(key) }
                    let matched = try rangeContains(key, context: subject.type) { type in
                        guard type == subject.type else { throw self.error(key, "range does not match switch subject") }
                        return subject
                    }
                    push(matched)
                } else {
                    let pattern = try require(key, subject.type)
                    push(subject)
                    push(pattern)
                    body.code.append(.binary(.eq, s))
                }
                if guarded {
                    // Only inspect a payload after matching its tag. A guarded
                    // case can fall through to a later case of the same tag.
                    body.code.append(.booleanBranch)
                    scopes.append([:])
                    if let (name, payload) = capture { try bind(name, payload, mutable: false) }
                    let mark = temporaries.count
                    let test = try require(tree.children(pattern).last!, .bool)
                    push(test)
                    _ = endOperands(mark, preserving: .void)
                    scopes.removeLast()
                    body.code += [.alternate, .literal(.bool, 0), .end]
                }
            }
            for _ in patterns.dropFirst() { body.code.append(.end) }
            body.code.append(.branch)
            if let (name, payload) = capture {
                scopes.append([:])
                try bind(name, payload, mutable: false)
            }
            let exits = try armBody(pair.last!)
            if capture != nil { scopes.removeLast() }
            allExit = allExit && exits
            body.code.append(.alternate)
        }
        if exhaustive {
            // A guarded pattern may fail even when all of its bits match.
            let covered = booleanCount > 0 ? combinations.count == (1 << booleanCount) : seen.count == casesOfType?.count
            guard covered else { throw error(id, "non-exhaustive switch") }
            body.code.append(.unreachable)
        } else {
            let exits = try armBody(parts.last!)
            allExit = allExit && exits
        }
        for _ in cases { body.code.append(.end) }
        if !allExit { releaseOwners(from: ownerMark) }
        return allExit
    }

    func statementSwitch(_ id: NodeID) throws -> Bool {
        let enclosing = switchLoopDepth
        switchLoopDepth = loopDepth
        defer { switchLoopDepth = enclosing }
        let before = initialized
        let possibleBefore = possiblyInitialized
        var common: Set<Int>?
        var possible = possibleBefore
        let exits = try lowerSwitch(id) { node in
            initialized = before
            possiblyInitialized = possibleBefore
            let exits: Bool
            if tree[node].kind == .block { exits = try statements(node) }
            else {
                discardedExpression = node
                defer { discardedExpression = nil }
                _ = try expr(node)
                _ = endOperands(0, preserving: .void)
                exits = false
            }
            if !exits {
                common = common?.intersection(initialized) ?? initialized
                possible.formUnion(possiblyInitialized)
            }
            // The next arm's patterns are evaluated on the unmatched path.
            initialized = before
            possiblyInitialized = possibleBefore
            return exits
        }
        initialized = common ?? before
        possiblyInitialized = possible
        return exits
    }
}
