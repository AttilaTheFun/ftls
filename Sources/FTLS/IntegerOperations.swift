import FTLSCore

extension ValueChecker {
    /// The backend conversion truncates or extends. Emit the necessary
    /// representability tests in the source type before losing any bits.
    func checkedConversion(_ value: Value, from: Scalar, to: Scalar) -> Value {
        let sourceBits = from.bits - (from.signed ? 1 : 0)
        let targetBits = to.bits - (to.signed ? 1 : 0)
        func reject(_ condition: Binary, _ bound: UInt64) {
            body.code += [.get(value.first), .literal(from, bound), .binary(condition, from),
                          .branch, .unreachable, .end]
        }
        if from.signed {
            if !to.signed { reject(.lt, 0) }
            else if sourceBits > targetBits { reject(.lt, UInt64.max << targetBits) }
        }
        if sourceBits > targetBits { reject(.gt, (UInt64(1) << targetBits) - 1) }
        body.code += [.get(value.first), .convert(from, to)]
        return scalar(to)
    }

    /// Swift accepts a separately typed shift count. A negative count
    /// reverses direction. Hardware masks counts, so handle shifts at or
    /// beyond the width *before* narrowing or negating the count.
    func shift(_ left: Bool, _ value: Value, by count: Value, at id: NodeID) throws -> Value {
        guard case .scalar(let type) = value.type, type.integer,
              case .scalar(let distance) = count.type, distance.integer else {
            throw error(id, "shift requires two scalar integers")
        }
        if let maximum = loopMaximum[count.first], maximum < type.bits {
            body.code += [.get(value.first), .get(count.first)]
            if distance != type { body.code.append(.convert(distance, type)) }
            body.code.append(.binary(left ? .shl : .shr, type))
            return scalar(type)
        }
        let result = allocate(value.type)
        func emit(left: Bool, negative: Bool) {
            let limit = negative ? UInt64(bitPattern: -Int64(type.bits)) : UInt64(type.bits)
            body.code += [.get(count.first), .literal(distance, limit), .binary(negative ? .le : .ge, distance), .branch]
            if !left && type.signed {
                body.code += [.get(value.first), .literal(type, UInt64(type.bits - 1)), .binary(.shr, type)]
            } else { body.code.append(.literal(type, 0)) }
            body.code += [.set(result.first), .alternate, .get(value.first), .get(count.first)]
            if negative { body.code.append(.negate(distance)) }
            if distance != type { body.code.append(.convert(distance, type)) }
            body.code += [.binary(left ? .shl : .shr, type), .set(result.first), .end]
        }
        if distance.signed {
            body.code += [.get(count.first), .literal(distance, 0), .binary(.lt, distance), .branch]
            emit(left: !left, negative: true)
            body.code.append(.alternate)
        }
        emit(left: left, negative: false)
        if distance.signed { body.code.append(.end) }
        return result
    }

    func shift(_ left: Bool, _ value: Value, by rhs: NodeID, at id: NodeID) throws -> Value {
        if tree[rhs].kind == .integer, case .scalar(let type) = value.type, type.integer {
            let (_, bits) = try tree.literal(rhs, nil, negative: false, target: index.target)
            if bits < type.bits {
                body.code += [.get(value.first), .literal(type, bits), .binary(left ? .shl : .shr, type)]
                return scalar(type)
            }
        }
        return try shift(left, value, by: expr(rhs), at: id)
    }
}
