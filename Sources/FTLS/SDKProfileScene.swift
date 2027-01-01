#if !os(WASI)
import FTLSCore

/// A capture-free builder. All SDK expressions, including the builder's
/// implicit calls, are resolved before reserving any guest memory.
struct SceneProgram {
    typealias Entry = SDKProfileFamilies.Entry
    indirect enum Expression {
        case text([UInt8])
        case lanes(String, [Float])
        case call(Entry, [Expression?])

        var type: String {
            switch self {
            case .text: "String"
            case .lanes(let type, _): type
            case .call(let entry, _): entry.result
            }
        }
    }

    let name: String
    let root, block: Expression

    init(tree: FileTree, function: Function, index: SDKProfileFamilies) throws {
        let imports = Set(tree.moduleImports.map(tree.text))
        let entries = index.entries.filter { imports.contains($0.module) }
        func error(_ n: NodeID, _ reason: String) -> CompilerDiagnostic {
            tree.file.error(Int(tree[n].offset), reason)
        }
        func only(_ matches: [Entry], _ n: NodeID, _ name: String) throws -> Entry {
            guard matches.count == 1, let first = matches.first else {
                throw error(n, "missing or ambiguous SDK declaration '\(name)' for these arguments")
            }
            return first
        }
        func scalar(_ n: NodeID) throws -> Float {
            var literal = n
            let negative = tree[n].kind == .prefix && tree.text(n) == "-"
            if negative, let operand = tree.children(n).first { literal = operand }
            let text = tree.text(literal)
            guard [.integer, .floating].contains(tree[literal].kind),
                  text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
                  let number = tree.floatLiteral(literal, negative: negative), number.isFinite else {
                throw error(n, "expected a finite decimal Float literal")
            }
            return number
        }

        // Match supplied arguments in order, skipping only indexed defaults.
        // The sole trailing closure is supplied separately by the caller.
        func positions(_ entry: Entry, _ args: [NodeID], _ trailing: Bool) -> [Int]? {
            if trailing && entry.parameters.last?.type != "() -> [Node]" { return nil }
            var matched: [Int] = []
            for (i, p) in entry.parameters.enumerated() {
                if trailing && i == entry.parameters.count - 1 { break }
                if matched.count < args.count {
                    let arg = args[matched.count]
                    let label = tree[arg].kind == .argument ? tree.text(arg) : "_"
                    if p.label == label { matched.append(i) }
                    else if !p.hasDefault { return nil }
                } else if !p.hasDefault { return nil }
            }
            return matched.count == args.count ? matched : nil
        }

        func expression(_ n: NodeID, expected: String? = nil, trailing: Bool = false) throws -> Expression {
            let spelling = tree.text(n)
            var args = Array(tree.children(n))
            let name: String, matches: [Entry]
            var receiver: Expression?
            switch tree[n].kind {
            case .string where expected == "String":
                guard spelling.first == "\"", spelling.last == "\"", !spelling.contains("\\"),
                      !spelling.hasPrefix("\"\"\""), spelling.utf8.count <= 1026 else {
                    throw error(n, "expected a plain string literal of at most 1024 bytes")
                }
                return .text(Array(spelling.utf8.dropFirst().dropLast()))
            case .array where expected == "Vector3":
                guard args.count == 3 else { throw error(n, "expected three Float components") }
                return .lanes("Vector3", try args.map(scalar) + [0])
            case .integer, .floating, .prefix:
                guard expected == "Float" else { throw error(n, "unexpected number") }
                return .lanes("Float", [try scalar(n)])
            case .call:
                guard spelling != function.name else { throw error(n, "shadowed SDK constructor") }
                name = spelling
                matches = entries.filter { $0.kind == "swift.init" && $0.owner == spelling }
            case .member where args.isEmpty:
                name = spelling
                matches = entries.filter {
                    $0.owner == expected && $0.name == spelling &&
                    ($0.kind == "swift.type.property" || $0.kind == "swift.enum.case" && $0.parameters.isEmpty)
                }
            case .invoke:
                guard !args.isEmpty else { throw error(n, "missing SDK member") }
                let member = args.removeFirst()
                guard tree[member].kind == .member else { throw error(member, "expected SDK member") }
                name = tree.text(member)
                if let base = tree.children(member).first {
                    let value = try expression(base)
                    receiver = value
                    matches = entries.filter { $0.kind == "swift.method" && $0.receiver == value.type && $0.name == name }
                } else {
                    matches = entries.filter {
                        $0.kind == "swift.enum.case" && $0.owner == expected && $0.name == name && !$0.parameters.isEmpty
                    }
                }
            default: throw error(n, "unsupported SDK expression '\(spelling)'")
            }
            let candidates = matches.filter { positions($0, args, trailing) != nil }
            let entry = try only(candidates, n, name)
            guard expected == nil || expected == entry.result else { throw error(n, "unexpected SDK type '\(entry.result)'") }
            var slots = [Expression?](repeating: nil, count: entry.parameters.count)
            guard let indices = positions(entry, args, trailing) else { throw error(n, "invalid arguments") }
            for (i, arg) in zip(indices, args) {
                var value = arg
                if tree[arg].kind == .argument {
                    guard tree.children(arg).count == 1, let child = tree.children(arg).first else {
                        throw error(arg, "invalid argument")
                    }
                    value = child
                }
                let type = entry.parameters[i].type
                let input = type.hasSuffix("?") ? String(type.dropLast()) : type
                slots[i] = try expression(value, expected: input)
            }
            if let receiver { slots.insert(receiver, at: 0) }
            return .call(entry, slots)
        }

        func builder(_ name: String, _ args: [Expression], at n: NodeID) throws -> Expression {
            let types = args.map(\.type)
            let entry = try only(entries.filter {
                $0.owner == "SceneBuilder" && $0.kind == "swift.type.method" && $0.name == name &&
                $0.parameters.map(\.type) == types && $0.result == "[Node]"
            }, n, name)
            return .call(entry, args)
        }

        let body = tree.children(function.body)
        guard function.parameters.isEmpty, function.result == "Scene", body.count == 1, var stmt = body.first else {
            throw error(function.body, "expected a parameterless function returning one Scene")
        }
        if tree[stmt].kind == .exit, let value = tree.children(stmt).first { stmt = value }
        let parts = tree.children(stmt)
        guard tree[stmt].kind == .builder, tree.text(stmt).isEmpty, parts.count == 2,
              let call = parts.first, tree[call].kind == .call, let closure = parts.last else {
            throw error(stmt, "expected a Scene initializer with one trailing builder")
        }
        name = function.name
        root = try expression(call, expected: "Scene", trailing: true)
        let nodes = tree.children(closure)
        guard nodes.count <= 8 else { throw error(closure, "at most eight builder expressions") }
        let elements = try nodes.map { try builder("buildExpression", [expression($0)], at: $0) }
        block = try builder("buildBlock", elements, at: closure)
    }
}

extension SDKProfile {
    func compileScene(_ file: SourceFile, grants: Set<String>) throws -> Candidate {
        guard index.abi == "swift-wasm-scene-v1", let families = index.generated else {
            throw Failure.mismatch("scene profile")
        }
        let (tree, function) = try clientFunction(file, sceneGrants: grants)
        let program = try SceneProgram(tree: tree, function: function, index: families)
        var emitter = SceneEmitter(profile: self, families: families, next: index.dataStart)
        return try emitter.emit(program)
    }
}
#endif
