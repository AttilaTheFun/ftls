/// A sound overapproximation for acyclic integer IR. Every operation must
/// be defined throughout its input intervals. We never assume a successful
/// return in order to exclude a trapping path.
struct IntervalProver {
    let location: ProofLocation
    let contract: RangeContract
    let verified: [Int: RangeContract]

    private struct Operand {
        var range: Interval
        // A local read can refine that slot on a branch. Its value may
        // also be an unchanged copy of an original input, even after the
        // slot that supplied the copy has been overwritten.
        var slot: Int?
        var original: Int?
    }

    private enum Item {
        case number(Operand)
        case predicate(Binary, Operand, Operand)
    }

    private typealias State = [Operand?]

    private struct Branch {
        var other: State?
        var hasElse = false
    }

    private var stack: [Item] = []
    private var branches: [Branch] = []

    init(location: ProofLocation, contract: RangeContract, verified: [Int: RangeContract]) {
        self.location = location
        self.contract = contract
        self.verified = verified
    }

    private func failure(_ message: String) -> CompilerDiagnostic {
        location.error("\(contract.name): " + message)
    }

    private mutating func number() throws -> Operand {
        guard case .number(let value) = stack.popLast() else {
            throw failure("expected an integer operand")
        }
        return value
    }

    private func check(_ range: Interval, inside domain: Interval, _ message: String) throws {
        guard domain.contains(range.lowerBound), domain.contains(range.upperBound) else {
            throw failure("\(message), inferred \(range), required \(domain)")
        }
    }

    mutating func verify(_ body: borrowing Body) throws {
        guard body.locals.count <= 1024, body.code.count <= 16_384,
              body.locals.allSatisfy({ $0.domain != nil }) else {
            throw failure("requires integer locals and at most 1,024 slots and 16,384 instructions")
        }
        var initial = State(repeating: nil, count: body.locals.count)
        for (i, input) in contract.inputs.enumerated() { initial[i] = Operand(range: input, original: i) }
        var state: State? = initial
        var returns = 0
        for op in body.code {
            switch op {
            case .booleanBranch, .loop, .test, .repeatLoop, .breakLoop, .continueLoop:
                // Even on dead paths, never confuse short-circuit control
                // delimiters with an enclosing if/else.
                throw failure("unsupported control flow")
            case .branch:
                guard let live = state else {
                    branches.append(Branch(other: nil))
                    continue
                }
                guard case .predicate(let condition, let lhs, let rhs) = stack.popLast(), stack.isEmpty else {
                    throw failure("expected a direct integer comparison")
                }
                state = refine(live, condition, lhs, rhs, when: true)
                branches.append(Branch(other: refine(live, condition, lhs, rhs, when: false)))
            case .alternate:
                guard stack.isEmpty, let branch = branches.popLast(), !branch.hasElse else {
                    throw failure("unsupported else")
                }
                branches.append(Branch(other: state, hasElse: true))
                state = branch.other
            case .end:
                guard stack.isEmpty, let branch = branches.popLast() else {
                    throw failure("unsupported merge")
                }
                state = merge(state, branch.other)
            default:
                if state == nil { continue }
                switch op {
                case .literal(let type, let bits):
                    let n = Int64(bitPattern: bits)
                    guard let domain = type.domain, domain.contains(n) else {
                        throw failure("expected a representable integer literal")
                    }
                    stack.append(.number(Operand(range: n...n)))
                case .get(let i):
                    guard var value = state?[i] else { throw failure("unknown local") }
                    value.slot = i
                    stack.append(.number(value))
                case .set(let i):
                    var value = try number()
                    guard stack.isEmpty else { throw failure("unsupported store") }
                    value.slot = nil
                    state?[i] = value
                case .binary(let op, let type):
                    guard let domain = type.domain else { throw failure("requires integer operands") }
                    let b = try number(), a = try number()
                    if op.comparison { stack.append(.predicate(op, a, b)) }
                    else {
                        let range = try arithmetic(op, a.range, b.range, domain)
                        stack.append(.number(Operand(range: range)))
                    }
                case .negate(let type):
                    guard let domain = type.domain else { throw failure("expected signed integer") }
                    let range = try arithmetic(.sub, 0...0, number().range, domain)
                    stack.append(.number(Operand(range: range)))
                case .call(let slot):
                    guard let callee = verified[slot] else {
                        throw failure("callee requires an earlier proof, recursion is unsupported")
                    }
                    for required in callee.inputs.reversed() {
                        let argument = try number().range
                        try check(argument, inside: required, "cannot establish input of \(callee.name)")
                    }
                    stack.append(.number(Operand(range: callee.output)))
                case .drop: _ = try number()
                case .exit:
                    let result = try number()
                    guard stack.isEmpty else { throw failure("unsupported return") }
                    try check(result.range, inside: contract.output, "cannot establish result")
                    if let input = contract.equalToInput, result.original != input,
                       contract.inputs[input].lowerBound != contract.inputs[input].upperBound {
                        throw failure("cannot establish equality with input \(input + 1)")
                    }
                    returns += 1
                    state = nil
                default: throw failure("unsupported instruction \(op)")
                }
            }
        }
        guard state == nil, stack.isEmpty, branches.isEmpty, returns > 0 else {
            throw failure("cannot establish a return on every path")
        }
    }

    private func arithmetic(_ op: Binary, _ a: Interval, _ b: Interval,
                            _ domain: Interval) throws -> Interval {
        guard [.add, .sub, .mul, .div].contains(op) else {
            throw failure("unsupported arithmetic '\(op.rawValue)'")
        }
        if op == .div && b.contains(0) { throw failure("possible division by zero") }
        // The extrema of these operations occur at corners of this
        // rectangle. A divisor interval cannot straddle zero here.
        var lo = Int64.max, hi = Int64.min
        for x in [a.lowerBound, a.upperBound] {
            for y in [b.lowerBound, b.upperBound] {
                let value: (partialValue: Int64, overflow: Bool)
                switch op {
                case .add: value = x.addingReportingOverflow(y)
                case .sub: value = x.subtractingReportingOverflow(y)
                case .mul: value = x.multipliedReportingOverflow(by: y)
                default: value = x.dividedReportingOverflow(by: y)
                }
                guard !value.overflow, domain.contains(value.partialValue) else {
                    throw failure("possible overflow in '\(op.rawValue)' for \(a) and \(b)")
                }
                lo = min(lo, value.partialValue)
                hi = max(hi, value.partialValue)
            }
        }
        return lo...hi
    }

    private func merge(_ a: State?, _ b: State?) -> State? {
        guard let a, let b else { return a ?? b }
        return zip(a, b).map { x, y in
            guard let x, let y else { return nil }
            let lo = min(x.range.lowerBound, y.range.lowerBound)
            let hi = max(x.range.upperBound, y.range.upperBound)
            return Operand(range: lo...hi, original: x.original == y.original ? x.original : nil)
        }
    }

    private func refine(_ input: State, _ op: Binary, _ a: Operand, _ b: Operand,
                        when yes: Bool) -> State? {
        switch op {
        case .gt: return refine(input, .lt, b, a, when: yes)
        case .ge: return refine(input, .le, b, a, when: yes)
        case .ne: return refine(input, .eq, a, b, when: !yes)
        case .lt where !yes: return refine(input, .le, b, a, when: true)
        case .le where !yes: return refine(input, .lt, b, a, when: true)
        default: break
        }
        var result = input
        let x = a.range, y = b.range
        if op == .eq {
            if !yes {
                if x.lowerBound == x.upperBound && x == y { return nil }
                // Removing an endpoint keeps the remaining set contiguous.
                // An interior hole needs a disjunction, so retain that range.
                for (variable, excluded) in [(a, y), (b, x)] {
                    guard let slot = variable.slot, excluded.lowerBound == excluded.upperBound else { continue }
                    let value = excluded.lowerBound
                    let r = variable.range
                    if r.lowerBound == value { result[slot]?.range = (value + 1)...r.upperBound }
                    if r.upperBound == value { result[slot]?.range = r.lowerBound...(value - 1) }
                }
                return result
            }
            let lo = max(x.lowerBound, y.lowerBound), hi = min(x.upperBound, y.upperBound)
            guard lo <= hi else { return nil }
            if let i = a.slot { result[i]?.range = lo...hi }
            if let i = b.slot { result[i]?.range = lo...hi }
        } else {
            let strict = op == .lt
            guard strict ? x.lowerBound < y.upperBound : x.lowerBound <= y.upperBound else { return nil }
            // Strict inequality above guarantees both endpoints can move.
            let delta: Int64 = strict ? 1 : 0
            if let i = a.slot { result[i]?.range = x.lowerBound...min(x.upperBound, y.upperBound - delta) }
            if let i = b.slot { result[i]?.range = max(y.lowerBound, x.lowerBound + delta)...y.upperBound }
        }
        return result
    }
}
