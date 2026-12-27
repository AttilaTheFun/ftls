import FTLSCore

extension ValueChecker {
    // Work in scalars, since one extended grapheme cluster can contain
    // multiple code points. The AST stores the original source spelling.
    static func scalarLiteral(_ spelling: String) -> Unicode.Scalar? {
        let scalars = spelling.unicodeScalars
        guard scalars.first == "\"", scalars.last == "\"" else { return nil }
        let value = scalars.dropFirst().dropLast()
        if value.first != "\\" {
            guard value.count == 1, let scalar = value.first, scalar != "\"",
                  scalar != "\n", scalar != "\r", scalar != "\0" else { return nil }
            return scalar
        }
        let escape = value.dropFirst()
        if escape.count == 1 {
            switch escape.first! {
            case "0": return "\0"
            case "n": return "\n"
            case "r": return "\r"
            case "t": return "\t"
            case "\\", "\"", "'": return escape.first
            default: return nil
            }
        }
        guard escape.starts(with: "u{".unicodeScalars), escape.last == "}" else { return nil }
        let digits = escape.dropFirst(2).dropLast()
        guard (1...8).contains(digits.count) else { return nil }
        var bits: UInt32 = 0
        for c in digits {
            bits <<= 4
            switch c.value {
            case 48...57: bits |= c.value - 48
            case 65...70: bits |= c.value - 55
            case 97...102: bits |= c.value - 87
            default: return nil
            }
        }
        return Unicode.Scalar(bits)
    }

    /// Lower an immediate Range/ClosedRange.contains without constructing
    /// storage. Evaluate bounds once, trap on an invalid range, then evaluate
    /// the argument once. Comparing the upper bound directly avoids overflow.
    func rangeContains(_ range: NodeID, argument: NodeID) throws -> Value {
        try rangeContains(range, context: hint(argument)) { type in try self.require(argument, type) }
    }

    func rangeContains(_ range: NodeID, context: ValueType?,
                       evaluate: (ValueType) throws -> Value) throws -> Value {
        let bounds = tree.children(range)
        let lower = bounds.first!, upper = bounds.last!
        let context = hint(lower) ?? hint(upper) ?? context
        let lo = snapshot(try expr(lower, expected: context))
        guard case .scalar(let s) = lo.type, s.integer || s == .unicode || s.floating else {
            throw error(range, "range membership requires comparable scalar bounds")
        }
        let hi = snapshot(try require(upper, lo.type))
        push(lo)
        push(hi)
        body.code += [.binary(.le, s), .not, .branch, .unreachable, .end]
        let x = try evaluate(lo.type)
        push(lo)
        push(x)
        body.code += [.binary(.le, s), .booleanBranch]
        push(x)
        push(hi)
        body.code += [.binary(tree.text(range) == "..." ? .le : .lt, s),
                      .alternate, .literal(.bool, 0), .end]
        return scalar(.bool)
    }
}
