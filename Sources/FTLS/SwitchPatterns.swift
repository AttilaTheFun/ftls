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

    /// Share pattern checking, short-circuit ordering and exhaustiveness
    /// between statement and value switches. Each arm emits its body once.
    func lowerSwitch(_ id: NodeID, armBody: (NodeID) throws -> Bool) throws -> Bool {
        let parts = tree.children(id)
        let first = parts.first
        let subject = try expr(first!)
        let s: Scalar
        let casesOfType = index.cases[subject.type]
        if case .scalar(let scalar) = subject.type, scalar.integer || scalar == .unicode { s = scalar }
        else if casesOfType != nil { s = .i32 }
        else { throw error(id, "expected integer, Unicode scalar or enum switch") }
        var allExit = true
        let exhaustive = tree.text(id) == "exhaustive"
        let cases = parts.dropFirst().dropLast(exhaustive ? 0 : 1)
        guard cases.count <= 64 else { throw error(id, "expected at most 64 switch cases") }
        var seen: Set<String> = []
        for arm in cases {
            let pair = tree.children(arm)
            // Each label after the first is evaluated only if every
            // earlier pattern in this case failed.
            let patterns = pair.dropLast()
            for (position, key) in patterns.enumerated() {
                if position != 0 { body.code += [.booleanBranch, .literal(.bool, 1), .alternate] }
                if let names = casesOfType {
                    guard tree[key].kind == .member, tree.children(key).isEmpty, names.contains(tree.text(key)),
                          seen.insert(tree.text(key)).inserted else { throw error(key, "expected a distinct enum case") }
                }
                if tree[key].kind == .binary, ["...", "..<"].contains(tree.text(key)) {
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
            }
            for _ in patterns.dropFirst() { body.code.append(.end) }
            body.code.append(.branch)
            let exits = try armBody(pair.last!)
            allExit = allExit && exits
            body.code.append(.alternate)
        }
        if exhaustive {
            guard seen.count == casesOfType?.count else { throw error(id, "non-exhaustive switch") }
            body.code.append(.unreachable)
        } else {
            let exits = try armBody(parts.last!)
            allExit = allExit && exits
        }
        for _ in cases { body.code.append(.end) }
        return allExit
    }

    func statementSwitch(_ id: NodeID) throws -> Bool {
        try lowerSwitch(id) { node in
            if tree[node].kind == .block { return try statements(node) }
            discardedExpression = node
            defer { discardedExpression = nil }
            _ = try expr(node)
            _ = endOperands(0, preserving: .void)
            return false
        }
    }
}
