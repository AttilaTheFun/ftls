/// Streaming, module-local optimizer for the materialized value IR. A
/// function can inline a previously checked leaf. It never needs to parse or
/// lower a body twice, nor retain an entire module of unoptimized IR.
struct ValueOptimizer {
    private struct Leaf {
        static let maxInstructions = 160
        let parameters: Int
        let temporaries: [Scalar]
        let code: [Instruction]

        init?(_ body: borrowing Body, parameters: Int) {
            guard body.locals.count <= 96, body.code.count <= Self.maxInstructions else { return nil }
            var end = body.code.endIndex
            if case .unreachable = body.code.last { end -= 1 }
            guard end > 0, case .exit = body.code[end - 1] else { return nil }
            let code = body.code.prefix(end - 1)
            for instruction in code {
                switch instruction {
                case .literal, .get, .binary, .convert, .negate, .squareRoot, .absolute, .not, .drop: break
                case .set(let i) where i >= parameters: break
                default: return nil
                }
            }
            self.parameters = parameters
            self.temporaries = Array(body.locals.dropFirst(parameters))
            self.code = Array(code)
        }

        func expand(in body: inout Body) -> Bool {
            // Only replace already evaluated local arguments. The leaf is
            // straight-line code and never writes back into its parameters.
            let start = body.code.count - parameters
            guard start >= 0, body.locals.count + temporaries.count < 2048 else { return false }
            var arguments: [Int] = []
            arguments.reserveCapacity(parameters)
            for op in body.code[start...] {
                guard case .get(let i) = op else { return false }
                arguments.append(i)
            }
            body.code.removeLast(parameters)
            let base = body.locals.count - parameters
            body.locals += temporaries
            for op in code {
                switch op {
                case .get(let i): body.code.append(.get(i < parameters ? arguments[i] : base + i))
                case .set(let i): body.code.append(.set(base + i))
                default: body.code.append(op)
                }
            }
            return true
        }
    }

    private var leaves: [Int: Leaf] = [:]
    private(set) var remaining = 32_768

    /// Replay the same bounded leaf table that a clean build would see.
    /// If either compilation is near the limit and their budgets differ,
    /// recompute the body, since eligibility can depend on the budget.
    mutating func restore(_ slot: Int, from previous: ValueOptimizer, budget: Int) -> Bool {
        guard budget == remaining || min(budget, remaining) >= Leaf.maxInstructions else { return false }
        if let leaf = previous.leaves[slot] {
            leaves[slot] = leaf
            remaining -= max(1, leaf.code.count)
        }
        return true
    }

    mutating func optimize(_ input: consuming Body, parameters: Int, slot: Int, target: Target) -> Body {
        // A tail-forwarding thunk owns its register mapping. It has
        // neither stack IR nor local copies of its incoming arguments.
        if input.forward != nil { return input }
        var result = Body(optimizeSelection: true)
        result.locals = input.locals
        result.code.reserveCapacity(input.code.count)
        var growth = min(1024, 128 + input.code.count)
        for op in input.code {
            if case .call(let target) = op, let leaf = leaves[target], leaf.code.count <= growth,
               leaf.expand(in: &result) {
                growth -= leaf.code.count
            } else { result.code.append(op) }
        }
        result.forwardCopies(parameters)
        result.borrowSnapshots(parameters)
        result.compactLocals(parameters)
        if result.code.count <= remaining, let leaf = Leaf(result, parameters: parameters) {
            leaves[slot] = leaf
            remaining -= max(1, leaf.code.count)
        }
        result.packFloats(for: target, parameters: parameters)
        return result
    }
}

private extension Body {
    /// A local with one definition is immutable over its lexical lifetime.
    /// Every local is definitely initialized at its uses. Loop-local lets
    /// are initialized on each iteration and cannot escape the body.
    mutating func forwardCopies(_ parameters: Int) {
        var writes = [Int](repeating: 0, count: locals.count)
        for i in 0..<parameters { writes[i] = 1 }
        var hasProducts = false
        for op in code {
            if case .set(let i) = op { writes[i] += 1 }
            if case .binary(.mul, let type) = op, type.integer { hasProducts = true }
        }
        var source = Array(locals.indices)
        var output: [Instruction] = []
        output.reserveCapacity(code.count)
        for op in code {
            switch op {
            case .get(let i): output.append(.get(source[i]))
            case .set(let dest):
                // This also peels multi-result copies, whose stores occur in
                // reverse order. Never forward a mutable source or destination.
                if case .get(let src) = output.last, writes[src] == 1, writes[dest] == 1 {
                    source[dest] = src
                    output.removeLast()
                } else { output.append(op) }
            default: output.append(op)
            }
        }
        if hasProducts { Self.simplifyProducts(&output, locals: locals, writes: writes) }
        code = output
    }

    /// Track inclusive bounds for nonnegative integers. The only facts
    /// retained for mutable slots come from the scalar type itself, so
    /// neither control-flow joins nor loop back edges need special cases.
    private static func simplifyProducts(_ code: inout [Instruction], locals: [Scalar], writes: [Int]) {
        func limit(_ type: Scalar) -> UInt64 {
            UInt64.max >> (64 - type.bits + (type.signed ? 1 : 0))
        }
        var bounds: [UInt64?] = locals.map { $0.integer && !$0.signed ? limit($0) : nil }
        for pc in code.indices {
            switch code[pc] {
            case .set(let dest) where writes[dest] == 1 && pc > 0 && locals[dest].integer:
                let type = locals[dest]
                switch code[pc - 1] {
                case .literal(let t, let value) where t == type && value <= limit(type):
                    bounds[dest] = value
                case .convert(let from, let to) where to == type && from.integer && pc >= 2:
                    if case .get(let src) = code[pc - 2], let value = bounds[src], value <= limit(type) {
                        bounds[dest] = value
                    }
                case .binary(.bitAnd, let t) where t == type && pc >= 3:
                    // A mask with one nonnegative operand cannot set the
                    // sign bit or introduce bits absent from that operand.
                    if case .get(let a) = code[pc - 3], case .get(let b) = code[pc - 2] {
                        let value = min(bounds[a] ?? .max, bounds[b] ?? .max)
                        if value <= limit(type) { bounds[dest] = value }
                    }
                default: break
                }
            case .binary(.mul, let type) where type.integer && pc >= 2:
                guard case .get(let a) = code[pc - 2], case .get(let b) = code[pc - 1],
                      let x = bounds[a], let y = bounds[b] else { continue }
                let (maximum, overflow) = x.multipliedReportingOverflow(by: y)
                if !overflow && maximum <= limit(type) { code[pc] = .binary(.wrapMul, type) }
            default: break
            }
        }
    }

    /// Borrow a mutable source only when every use of the snapshot is
    /// within the same straight-line region and precedes its next write.
    /// Requiring a multiply-written source also prevents alias chains.
    mutating func borrowSnapshots(_ parameters: Int) {
        var lastRead = [Int](repeating: -1, count: locals.count)
        var writes = [Int](repeating: 0, count: locals.count)
        for i in 0..<parameters { writes[i] = 1 }
        for (i, op) in code.enumerated() {
            switch op {
            case .get(let src): lastRead[src] = i
            case .set(let dest): writes[dest] += 1
            default: break
            }
        }
        var nextWrite = [Int](repeating: code.count, count: locals.count)
        var alias = [Int](repeating: -1, count: locals.count)
        var boundary = code.count
        var changed = false
        for i in code.indices.reversed() {
            switch code[i] {
            case .set(let d):
                if i > 0, d >= parameters, writes[d] == 1, lastRead[d] > i,
                   lastRead[d] < boundary, case .get(let src) = code[i - 1],
                   writes[src] > 1, lastRead[d] < nextWrite[src] {
                    alias[d] = src
                    changed = true
                }
                nextWrite[d] = i
            case .get, .literal, .binary, .negate, .not, .squareRoot, .convert, .drop: break
            default: boundary = i
            }
        }
        guard changed else { return }
        var output: [Instruction] = []
        output.reserveCapacity(code.count)
        for op in code {
            switch op {
            case .set(let d) where alias[d] >= 0: output.removeLast()
            case .get(let src) where alias[src] >= 0: output.append(.get(alias[src]))
            default: output.append(op)
            }
        }
        code = output
    }

    mutating func compactLocals(_ parameters: Int) {
        var reads = [Int](repeating: 0, count: locals.count)
        var writes = reads
        for op in code {
            switch op {
            case .get(let i): reads[i] += 1
            case .set(let i): writes[i] += 1
            default: break
            }
        }
        var output: [Instruction] = []
        output.reserveCapacity(code.count)
        var slots = Array(locals.indices)
        var live = Array(locals.prefix(parameters))
        for op in code {
            if case .get(let i) = op, i >= parameters, reads[i] == 1, writes[i] == 1,
               case .set(let j) = output.last, i == j {
                output.removeLast()
                continue
            }
            if case .set(let i) = op, reads[i] == 0 {
                // Arithmetic and calls can trap. Drop the value, preserving
                // the producer unless it was just a local load or a literal.
                switch output.last {
                case .get, .literal: output.removeLast()
                default: output.append(.drop)
                }
                continue
            }
            output.append(op)
        }
        // Allocate in the original order even for multi-result calls, whose
        // stores run backwards. This keeps independent SIMD lanes adjacent.
        var used = [Bool](repeating: false, count: locals.count)
        for op in output {
            if case .set(let i) = op { used[i] = true }
        }
        for i in parameters..<locals.count where used[i] {
            slots[i] = live.count
            live.append(locals[i])
        }
        for i in output.indices {
            switch output[i] {
            case .set(let j): output[i] = .set(slots[j])
            case .get(let j): output[i] = .get(slots[j])
            default: break
            }
        }
        code = output
        locals = live
    }
}
