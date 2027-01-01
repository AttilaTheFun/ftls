import FTLSCore

private struct Binding {
    let slot: Int
    let type: Scalar
    let mutable: Bool
}

/// One owner per function. The declaration index is immutable across bodies.
struct Checker: ~Copyable {
    let tree: FileTree
    let index: Index
    let declaration: Declaration
    let configuration: Configuration
    private var scopes: [[String: Binding]] = [[:]]
    private var body = Body()
    private var depth = 0

    init(tree: FileTree, index: Index, declaration: Declaration, configuration: Configuration) {
        self.tree = tree
        self.index = index
        self.declaration = declaration
        self.configuration = configuration
    }

    private func error(_ id: NodeID, _ message: String) -> CompilerDiagnostic {
        tree.file.error(Int(tree[id].offset), message)
    }

    private func lookup(_ name: String) -> Binding? {
        for scope in scopes.reversed() {
            if let value = scope[name] { return value }
        }
        return nil
    }

    private mutating func bind(_ id: NodeID, _ type: Scalar, mutable: Bool) throws {
        let name = tree.text(id)
        let scope = scopes.count - 1
        guard scopes[scope][name] == nil else { throw error(id, "duplicate binding '\(name)'") }
        scopes[scope][name] = Binding(slot: body.locals.count, type: type, mutable: mutable)
        body.locals.append(type)
    }

    consuming func check() throws -> Body {
        body.optimizeSelection = configuration.optimize
        for (id, type) in zip(declaration.function.parameters, declaration.signature.parameters) {
            try bind(id, type, mutable: false)
        }
        let block = declaration.function.body
        let returns = try statements(block)
        if declaration.signature.result != .void {
            guard returns else { throw error(block, "missing return in '\(declaration.function.name)'") }
            // The Wasm validator cannot infer that both arms of an if returned.
            body.code.append(.unreachable)
        }
        return body
    }

    private mutating func statements(_ block: NodeID) throws -> Bool {
        depth += 2
        defer { depth -= 2 }
        guard depth <= 72 else { throw error(block, "block nesting exceeds checking limit") }
        scopes.append([:])
        defer { scopes.removeLast() }
        var returns = false
        for id in tree.children(block) {
            let children = tree.children(id)
            let result = declaration.signature.result
            switch tree[id].kind {
            case .variable, .constant:
                let type: Scalar
                if tree.text(children.first!).isEmpty {
                    guard configuration.typeChecking != .explicit else {
                        throw error(id, "Explicit requires a type annotation")
                    }
                    type = try expr(children.last!)
                    guard type != .void else { throw error(id, "expected a non-Void initializer") }
                } else {
                    type = try tree.bindingType(id, index.target)
                    try value(children.last!, as: type)
                }
                try bind(id, type, mutable: tree[id].kind == .variable)
                body.code.append(.set(body.locals.count - 1))
            case .assign:
                let lhs = children.first!
                guard tree[lhs].kind == .reference, let target = lookup(tree.text(lhs)), target.mutable else {
                    throw error(lhs, "assignment requires a mutable local variable")
                }
                try value(children.last!, as: target.type)
                body.code.append(.set(target.slot))
            case .exit:
                if let rhs = children.first {
                    try value(rhs, as: result)
                } else if result != .void {
                    throw error(id, "return requires a \(result.spelling) value")
                }
                body.code.append(.exit)
                returns = true
            case .branch:
                let condition = body.code.count
                try value(children.first!, as: .bool)
                let branch = body.code.count, locals = body.locals.count
                body.code.append(.branch)
                let yes = try statements(children[children.startIndex + 1])
                if children.count == 3 {
                    body.code.append(.alternate)
                    let no = try statements(children.last!)
                    returns = returns || (yes && no)
                }
                body.code.append(.end)
                if configuration.optimize && children.count == 2 {
                    body.selectAssignment(condition: condition, branch: branch, outerLocals: locals)
                }
            case .loop:
                body.code.append(.loop)
                try value(children.first!, as: .bool)
                body.code.append(.test)
                _ = try statements(children.last!)
                body.code.append(.repeatLoop)
            default:
                if block == declaration.function.body && tree.children(block).count == 1 && result != .void {
                    try value(id, as: result)
                    body.code.append(.exit)
                    returns = true
                } else if try expr(id) != .void {
                    body.code.append(.drop)
                }
            }
        }
        return returns
    }

    private mutating func value(_ id: NodeID, as expected: Scalar) throws {
        let actual = try expr(id, expected: expected)
        guard actual == expected else {
            throw error(id, "expected \(expected.spelling), got \(actual.spelling)")
        }
    }

    /// Look for a concrete operand to contextualize a leading literal.
    private func hint(_ id: NodeID) -> Scalar? {
        let name = tree.text(id)
        switch tree[id].kind {
        case .reference: return lookup(name)?.type
        case .call: return Scalar.resolve(name, index.target) ?? index.names[name].map { index.declarations[$0].signature.result }
        case .boolean: return .bool
        case .prefix: return hint(tree.children(id).first!)
        case .binary:
            if Binary(rawValue: name)?.comparison == true { return .bool }
            for child in tree.children(id) {
                if let type = hint(child) { return type }
            }
            return nil
        default: return nil
        }
    }

    private mutating func expr(_ id: NodeID, expected: Scalar? = nil) throws -> Scalar {
        depth += 1
        defer { depth -= 1 }
        guard depth <= 72 else { throw error(id, "expression nesting exceeds checking limit") }
        let name = tree.text(id)
        switch tree[id].kind {
        case .integer, .floating:
            return try literal(id, expected, negative: false)
        case .boolean:
            body.code.append(.literal(.bool, name == "true" ? 1 : 0))
            return .bool
        case .reference:
            guard let binding = lookup(name) else { throw error(id, "unknown local '\(name)'") }
            body.code.append(.get(binding.slot))
            return binding.type
        case .prefix: return try prefix(id, expected)
        case .binary: return try infix(id, expected)
        case .call: return try call(id)
        default: throw error(id, "expected a value expression")
        }
    }

    private mutating func prefix(_ id: NodeID, _ expected: Scalar?) throws -> Scalar {
        let name = tree.text(id)
        let children = tree.children(id)
        let child = children.first!
        if name == "!" {
            try value(child, as: .bool)
            body.code.append(.not)
            return .bool
        }
        guard name == "-" else { throw error(id, "unsupported prefix '\(name)'") }
        if [.integer, .floating].contains(tree[child].kind) {
            return try literal(child, expected, negative: true)
        }
        let type = try expr(child, expected: expected)
        guard type.signed || type.floating else { throw error(id, "cannot negate \(type.spelling)") }
        body.code.append(.negate(type))
        return type
    }

    private mutating func infix(_ id: NodeID, _ expected: Scalar?) throws -> Scalar {
        let name = tree.text(id)
        let children = tree.children(id)
        guard let op = Binary(rawValue: name) else { throw error(id, "unsupported operator '\(name)'") }
        let lhs = children.first!, rhs = children.last!
        guard op != .shl, op != .shr else { throw error(id, "shift requires the value checker") }
        if op == .and || op == .or {
            try value(lhs, as: .bool)
            body.code.append(.booleanBranch)
            if op == .and { try value(rhs, as: .bool) }
            else { body.code.append(.literal(.bool, 1)) }
            body.code.append(.alternate)
            if op == .or { try value(rhs, as: .bool) }
            else { body.code.append(.literal(.bool, 0)) }
            body.code.append(.end)
            return .bool
        }
        let context = op.comparison ? nil : expected
        let type = try expr(lhs, expected: context ?? hint(rhs))
        try value(rhs, as: type)
        guard type.integer || (type == .bool && [.eq, .ne].contains(op)) ||
              (type.floating && (op.comparison || [.add, .sub, .mul, .div].contains(op))) else {
            throw error(id, "'\(name)' unavailable for \(type.spelling)")
        }
        body.emit(op, type, optimize: configuration.optimize)
        return op.comparison ? .bool : type
    }

    private mutating func call(_ id: NodeID) throws -> Scalar {
        let name = tree.text(id)
        let children = tree.children(id)
        guard lookup(name) == nil else { throw error(id, "'\(name)' is not callable") }
        if let target = Scalar.resolve(name, index.target), target.floating, let arg = children.first, children.count == 1 {
            let from = try expr(arg, expected: hint(arg) ?? target)
            guard from.integer || from.floating else { throw error(id, "expected numeric argument") }
            if target != from { body.code.append(.convert(from, target)) }
            return target
        }
        guard let slot = index.names[name] else { throw error(id, "unknown function '\(name)'") }
        let signature = index.declarations[slot].signature
        guard signature.parameters.count == children.count else {
            throw error(id, "'\(name)' expects \(signature.parameters.count) arguments")
        }
        for (arg, type) in zip(children, signature.parameters) { try value(arg, as: type) }
        body.code.append(.call(slot))
        return signature.result
    }

    private mutating func literal(_ id: NodeID, _ expected: Scalar?, negative: Bool) throws -> Scalar {
        let (type, bits) = try tree.literal(id, expected, negative: negative, target: index.target)
        body.code.append(.literal(type, bits))
        return type
    }
}

extension FileTree {
    /// Stock Swift rounds floating literals through Double. Going directly
    /// to binary32 differs when the binary64 value lands on a midpoint.
    func floatLiteral(_ id: NodeID, negative: Bool = false) -> Float? {
        let digits = text(id).filter { $0 != "_" }
        if self[id].kind == .floating, let value = Double(digits) {
            return Float(negative ? -value : value)
        }
        // Integer literals convert directly. Their zero has no sign.
        guard self[id].kind == .integer, let value = Float(digits), value.isFinite else { return nil }
        return negative && value != 0 ? -value : value
    }

    func literal(_ id: NodeID, _ expected: Scalar?, negative: Bool, target: Target) throws -> (Scalar, UInt64) {
        let type = expected ?? (self[id].kind == .floating ? .f64 : (target == .wasm ? .int : .nativeInt))
        if type == .f32, let number = floatLiteral(id, negative: negative) {
            return (type, UInt64(number.bitPattern))
        }
        let digits = self.text(id).filter { $0 != "_" }
        let text = (negative ? "-" : "") + digits
        let bits: UInt64
        if type == .f64, let number = Double(text), number.isFinite {
            bits = number.bitPattern
        } else if type.integer && self[id].kind == .integer {
            let radix = ["0x": 16, "0o": 8, "0b": 2][String(digits.prefix(2))] ?? 10
            let max = UInt64.max >> (64 - type.bits + (type.signed ? 1 : 0))
            guard let magnitude = UInt64(digits.dropFirst(radix == 10 ? 0 : 2), radix: radix),
                  (!negative || type.signed), magnitude <= max + (negative ? 1 : 0) else {
                throw file.error(Int(self[id].offset), "literal out of range for \(type.spelling)")
            }
            bits = negative ? 0 &- magnitude : magnitude
        } else {
            throw file.error(Int(self[id].offset), "invalid \(type.spelling) literal '\(text)'")
        }
        return (type, bits)
    }
}

extension Checker {
    // Check a subtree of the parsed method chain, with only the scalar
    // snapshot in scope. The node itself is never a guest binding.
    static func snapshotExpression(_ expression: NodeID, in tree: FileTree, inputs: [NodeID],
                                   result: Scalar = .f32) throws -> Body {
        let fn = Function(name: "$snapshot", offset: 0, parameters: inputs, result: result.spelling, body: expression)
        let signature = Signature(parameters: Array(repeating: .f32, count: inputs.count), result: result)
        var checker = Checker(tree: tree, index: try Index([], target: .wasm),
                              declaration: Declaration(function: fn, signature: signature), configuration: .init())
        for input in inputs { try checker.bind(input, .f32, mutable: false) }
        try checker.value(expression, as: result)
        return checker.body
    }
}
