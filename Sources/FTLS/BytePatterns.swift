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

    /// Case comparisons are pure, so alternatives can share a single
    /// branch. A matching continue still targets the enclosing loop.
    func byteSwitch(_ id: NodeID) throws -> Bool {
        let parts = tree.children(id)
        guard tree.text(id).isEmpty, (3...66).contains(parts.count) else {
            throw error(id, "byte switch requires 1 to 64 cases followed by default")
        }
        let input = try require(parts.first!, .scalar(.u8))
        let cases = parts.dropFirst().dropLast()
        func lowerArm(_ node: NodeID) throws -> Bool {
            if tree[node].kind == .block { return try statements(node) }
            discardedExpression = node
            defer { discardedExpression = nil }
            _ = try expr(node)
            _ = endOperands(0, preserving: .void)
            return false
        }
        var allExit = true
        for arm in cases {
            let contents = tree.children(arm)
            for (i, pattern) in contents.dropLast().enumerated() {
                if tree[pattern].kind == .binary, ["...", "..<"].contains(tree.text(pattern)) {
                    let limits = tree.children(pattern)
                    let low = try byteConstant(limits.first!)
                    let high = try byteConstant(limits.last!)
                    guard low <= high else { throw error(pattern, "reversed case range") }
                    body.code += [.get(input.first), .literal(.u8, low), .binary(.ge, .u8),
                                  .get(input.first), .literal(.u8, high),
                                  .binary(tree.text(pattern) == "..." ? .le : .lt, .u8), .binary(.bitAnd, .bool)]
                } else {
                    let value = try byteConstant(pattern)
                    body.code += [.get(input.first), .literal(.u8, value), .binary(.eq, .u8)]
                }
                if i > 0 { body.code.append(.binary(.bitOr, .bool)) }
            }
            body.code.append(.branch)
            let exits = try lowerArm(contents.last!)
            allExit = allExit && exits
            body.code.append(.alternate)
        }
        let fallback = try lowerArm(parts.last!)
        for _ in cases { body.code.append(.end) }
        return allExit && fallback
    }
}
