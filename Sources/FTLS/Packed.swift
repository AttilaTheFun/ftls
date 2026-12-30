/// The public boundary stays scalar. A packed instruction combines four
/// adjacent independent operations, optionally broadcasting either input.
/// Compact indices keep the scalar instruction stride unchanged.
struct PackedOperation {
    let op: Binary
    let left: UInt16
    let right: UInt16
    let broadcastLeft: Bool
    let broadcastRight: Bool
    let group: UInt16
}

struct PackedLane {
    let group: Int
    let lane: Int
}

extension Body {
    private func laneOperation(at i: Int) -> (left: Int, right: Int, op: Binary, result: Int)? {
        guard case .get(let a) = code[i], case .get(let b) = code[i + 1],
              case .binary(let op, .f32) = code[i + 2], case .set(let c) = code[i + 3],
              op == .add || op == .sub || op == .mul || op == .div else { return nil }
        return (a, b, op, c)
    }

    /// On ARM64 keep packed temporaries in v25...v31 after the last call, without
    /// changing the scalar ABI or needing a second spill mechanism. Wasm
    /// provides arbitrary v128 locals, including across calls.
    mutating func packFloats(for target: Target, parameters: Int) {
        guard code.count >= 16, locals.count <= Int(UInt16.max), locals.contains(.f32) else { return }
        var writes = [Int](repeating: 0, count: locals.count)
        var i = 0
        for (position, op) in code.enumerated() {
            switch op {
            case .call, .witnessBool, .witnessString: if target != .wasm { i = position + 1 }
            default: break
            }
            if case .set(let i) = op { writes[i] += 1 }
        }
        var cursor = 0
        var output: [Instruction] = []
        while i <= code.count - 16 && (target == .wasm || packedCount < 7) {
            defer { i += 1 }
            guard let first = laneOperation(at: i), first.result >= parameters,
                  first.result + 4 <= locals.count,
                  let second = laneOperation(at: i + 4) else { continue }
            let lhs = first.left == second.left ? 0 : 1
            let rhs = first.right == second.right ? 0 : 1
            let range = first.result..<(first.result + 4)
            var valid = true
            for lane in 0..<4 {
                guard let item = laneOperation(at: i + 4 * lane), item.op == first.op,
                      item.left == first.left + lhs * lane, item.right == first.right + rhs * lane,
                      item.result == first.result + lane, writes[item.result] == 1,
                      !range.contains(item.left), !range.contains(item.right) else {
                    valid = false
                    break
                }
            }
            if !valid { continue }
            output += code[cursor..<i]
            let op = PackedOperation(op: first.op, left: UInt16(first.left), right: UInt16(first.right),
                                     broadcastLeft: lhs == 0, broadcastRight: rhs == 0, group: UInt16(packedCount))
            output.append(.packed(op))
            for lane in 0..<4 { packed[first.result + lane] = PackedLane(group: packedCount, lane: lane) }
            packedCount += 1
            i += 15
            cursor = i + 1
        }
        if cursor > 0 {
            output += code[cursor...]
            code = output
        }
    }
}
