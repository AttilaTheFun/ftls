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

    // UInt8 construction is total. For wider inputs validate before
    // narrowing. The unsigned bounds check also rejects negative Ints.
    func unicodeScalar(_ input: NodeID, expected: ValueType?) throws -> Value {
        let direct = tree[input].kind == .integer && expected == .scalar(.unicode)
        let value = try expr(input, expected: direct ? .scalar(.u8) : nil)
        guard case .scalar(let source) = value.type,
              [.u8, .u16, .u32, .int, .nativeInt].contains(source) else {
            throw error(input, "expected UInt8, UInt16, UInt32 or Int")
        }
        if source == .u8 {
            push(value)
            return scalar(.unicode)
        }
        let word: Scalar = source.bits == 64 ? .u64 : .u32
        let result = zero(.optional(.scalar(.unicode)))
        // Accept [0, D800) and [E000, 110000) using wrapping subtraction.
        body.code += [.get(value.first), .literal(word, 0xd800), .binary(.lt, word),
                      .booleanBranch, .literal(.bool, 1), .alternate,
                      .get(value.first), .literal(word, 0xe000), .binary(.wrapSub, word),
                      .literal(word, 0x102000), .binary(.lt, word), .end,
                      .set(result.first), .get(result.first), .branch, .get(value.first)]
        if source.bits == 64 { body.code.append(.convert(source, .u32)) }
        body.code += [.set(result.first + 1), .end]
        return result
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
        if lo.type == .character {
            let hi = snapshot(try require(upper, .character))
            // Characters are materialized as one grapheme per string. Use
            // Swift's Unicode ordering, including canonical equivalence.
            stringCall(.less, hi, lo)
            body.code += [.branch, .unreachable, .end]
            let x = try evaluate(.character)
            stringCall(.less, x, lo)
            body.code += [.not, .booleanBranch]
            if tree.text(range) == "..." {
                stringCall(.less, hi, x)
                body.code.append(.not)
            } else { stringCall(.less, x, hi) }
            body.code += [.alternate, .literal(.bool, 0), .end]
            return scalar(.bool)
        }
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
