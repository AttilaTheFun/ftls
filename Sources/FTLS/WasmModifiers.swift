import FTLSCore

/// A host describes a closed set of value-returning Swift methods. It owns
/// their semantics, default arguments, and persistent state. Increment the
/// version on any change to the surface, including the order of the methods.
public struct WasmModifierInterface: Sendable {
    public struct Parameter: Sendable {
        public enum Kind: String, Sendable { case float = "Float", int = "Int" }
        public let label: String
        public let kind: Kind
        public let hasDefault: Bool

        public init(_ label: String, _ kind: Kind, hasDefault: Bool = false) {
            self.label = label
            self.kind = kind
            self.hasDefault = hasDefault
        }
    }

    public struct Method: Sendable {
        public let module: String
        public let name: String
        public let parameters: [Parameter]

        public init(_ module: String, _ name: String, _ parameters: [Parameter] = []) {
            self.module = module
            self.name = name
            self.parameters = parameters
        }
    }

    public let version: UInt32
    public let module: String
    public let receiver: String
    public let entry: String
    public let methods: [Method]
    /// Ordered Swift argument labels for the host's Float snapshot.
    public let floatInputs: [String]
    let valid: Bool

    public init(version: UInt32, module: String, receiver: String, entry: String, methods: [Method],
                floatInputs: [String] = []) {
        self.floatInputs = floatInputs
        self.version = version
        self.module = module
        self.receiver = receiver
        self.entry = entry
        self.methods = methods
        self.valid = floatInputs.count <= 16 && Set(floatInputs).count == floatInputs.count &&
            floatInputs.allSatisfy { !$0.isEmpty && $0 != "_" } &&
            version != 0 && !module.isEmpty && !receiver.isEmpty && !entry.isEmpty &&
            (1...128).contains(methods.count) && methods.allSatisfy { method in
                !method.module.isEmpty && !method.name.isEmpty && method.parameters.count <= 6 &&
                method.parameters.allSatisfy { !$0.label.isEmpty && $0.label != "_" } &&
                Set(method.parameters.map(\.label)).count == method.parameters.count
            }
    }

    /// Specialize a single modifier chain into a bounded command
    /// buffer. No Swift value or pointer crosses the guest boundary.
    public func compile(_ source: SourceFile, fuel: UInt32 = 1_000_000,
                        parser: any SourceParser = NativeParser()) throws -> [UInt8] {
        let tree = try parser.parse(source)
        try tree.checkDeclarationSupport()
        if let first = tree.classOffsets.first {
            throw tree.file.error(first.name, "classes are unsupported in Wasm modifiers")
        }
        func error(_ id: NodeID, _ message: String) -> CompilerDiagnostic {
            source.error(Int(tree[id].offset), message)
        }
        guard valid else { throw source.error(0, "invalid modifier interface") }
        let imports = Set(tree.moduleImports.map(tree.text))
        let modules = Set(methods.map(\.module)).union([module])
        for node in tree.moduleImports where !modules.contains(tree.text(node)) {
            throw error(node, "unsupported modifier module '\(tree.text(node))'")
        }
        guard imports.contains(module) else { throw source.error(0, "expected import \(module)") }
        guard !tree.importsFoundation, tree.records.isEmpty, tree.aliases.isEmpty, tree.protocols.isEmpty,
              tree.enumerations.isEmpty, tree.operators.isEmpty, tree.directives.isEmpty,
              tree.staticProperties.isEmpty, tree.functions.count == 1,
              let fn = tree.functions.first, fn.kind == .free, fn.name == entry,
              !fn.isThrowing, fn.parameters.count == 1 + floatInputs.count, let parameter = fn.parameters.first,
              tree.children(parameter).count == 1, let type = tree.children(parameter).first,
              tree.text(type) == receiver, fn.result == receiver else {
            let extra = floatInputs.map { ", " + $0 + ": Float" }.joined()
            throw source.error(0, "expected func \(entry)(_ value: \(receiver)\(extra)) -> \(receiver)")
        }
        let inputs = Array(fn.parameters.dropFirst())
        var locals = Set([tree.text(parameter)])
        for (input, name) in zip(inputs, floatInputs) {
            let children = tree.children(input)
            guard children.count == 2, tree.text(children.first!) == "Float",
                  tree.text(children.last!) == name, locals.insert(tree.text(input)).inserted else {
                throw error(input, "expected distinct snapshot argument '\(name): Float'")
            }
        }
        func appendChain(_ expression: NodeID, from name: String, to calls: inout [NodeID]) throws {
            var base = expression
            var chain: [NodeID] = []
            while tree[base].kind == .invoke {
                guard calls.count + chain.count < 64, let member = tree.children(base).first,
                      tree[member].kind == .member, let parent = tree.children(member).first else {
                    throw error(base, "expected a chain of at most 64 method calls")
                }
                chain.append(base)
                base = parent
            }
            guard tree[base].kind == .reference, tree.text(base) == name else {
                throw error(base, "expected '\(name)' as the modifier receiver")
            }
            calls.append(contentsOf: chain.reversed())
        }

        // Fuse immutable receiver bindings into the selected table. Each
        // binding must extend its predecessor, so no operation is dropped.
        let statements = tree.children(fn.body)
        guard let last = statements.last, statements.count <= 65 else {
            throw error(fn.body, "expected a result after at most 64 modifier bindings")
        }
        var prefix: [NodeID] = []
        var baseName = tree.text(parameter)
        for binding in statements.dropLast() {
            let parts = tree.children(binding)
            let name = tree.text(binding)
            guard tree[binding].kind == .constant, parts.count == 2,
                  let type = parts.first, let value = parts.last,
                  tree.text(type).isEmpty || tree.text(type) == receiver,
                  name != "_", locals.insert(name).inserted else {
                throw error(binding, "expected a distinct immutable \(receiver) binding")
            }
            try appendChain(value, from: baseName, to: &prefix)
            baseName = name
        }

        func commandTable(_ expression: NodeID) throws -> ModifierTable {
            var calls = prefix
            try appendChain(expression, from: baseName, to: &calls)
            var computed: [(word: Int, expression: Body)] = []
            var words: [UInt32] = []
            words.reserveCapacity(calls.count * 8)
            for call in calls {
                let member = tree.children(call).first!
                let name = tree.text(member)
                let matches = methods.indices.filter { methods[$0].name == name && imports.contains(methods[$0].module) }
                guard matches.count == 1, let slot = matches.first else {
                    throw error(member, "unknown or ambiguous modifier '\(name)' in imported modules")
                }
                let start = words.count
                words.append(UInt32(slot + 1))
                words.append(contentsOf: repeatElement(0, count: 7))
                var arguments = tree.children(call).dropFirst()
                for (i, formal) in methods[slot].parameters.enumerated() {
                    guard let arg = arguments.first, tree[arg].kind == .argument,
                          tree.text(arg) == formal.label, var literal = tree.children(arg).first else {
                        if formal.hasDefault { continue }
                        throw error(member, "expected argument '\(formal.label)' in '\(name)'")
                    }
                    arguments = arguments.dropFirst()
                    words[start + 1] |= 1 << i
                    if !inputs.isEmpty, formal.kind == .float,
                       tree[literal].kind != .integer, tree[literal].kind != .floating {
                        let body = try Checker.snapshotExpression(literal, in: tree, inputs: inputs)
                        computed.append((start + 2 + i, body))
                        continue
                    }
                    let negative = tree[literal].kind == .prefix && tree.text(literal) == "-"
                    if negative, let child = tree.children(literal).first { literal = child }
                    guard tree[literal].kind == .integer || tree[literal].kind == .floating else {
                        throw error(literal, "expected a numeric literal for '\(formal.label)'")
                    }
                    let (_, bits) = try tree.literal(literal, formal.kind == .float ? .f32 : .int,
                                                     negative: negative, target: .wasm)
                    words[start + 2 + i] = UInt32(truncatingIfNeeded: bits)
                }
                if let extra = arguments.first { throw error(extra, "unexpected argument in '\(name)'") }
            }
            return ModifierTable(words: words, computed: computed)
        }
        func result(_ statement: NodeID) throws -> (value: NodeID, returned: Bool) {
            if tree[statement].kind != .exit { return (statement, false) }
            let values = tree.children(statement)
            guard values.count == 1, let value = values.first else {
                throw error(statement, "expected a modifier value after return")
            }
            return (value, true)
        }

        func singleValue(_ block: NodeID) throws -> (value: NodeID, returned: Bool) {
            let nodes = tree.children(block)
            guard tree[block].kind == .block, nodes.count == 1, let statement = nodes.first else {
                throw error(block, "expected one modifier expression")
            }
            return try result(statement)
        }
        let (root, returned) = try result(last)
        let kind = tree[root].kind
        if statements.count > 1 && !returned && kind != .branch {
            throw error(last, "expected return after a modifier binding")
        }
        guard kind == .branch || kind == .conditional else {
            return try WebAssembly.modifiers(version: version, table: commandTable(root),
                                            fuel: fuel, inputs: inputs.count)
        }
        let parts = tree.children(root)
        guard parts.count == 3, !inputs.isEmpty else {
            throw error(root, "expected an inspector condition with two modifier expressions")
        }
        let test = try Checker.snapshotExpression(parts.first!, in: tree, inputs: inputs, result: .bool)
        let yes = parts[parts.startIndex + 1], no = parts.last!
        let first: NodeID, second: NodeID
        if kind == .branch {
            let lhs = try singleValue(yes), rhs = try singleValue(no)
            guard lhs.returned == rhs.returned, lhs.returned || returned || statements.count == 1 else {
                throw error(root, "expected both branches to return a modifier value the same way")
            }
            first = lhs.value
            second = rhs.value
        } else {
            first = yes
            second = no
        }
        return try WebAssembly.modifiers(version: version, table: commandTable(first), fuel: fuel,
                                        inputs: inputs.count, choice: (test, commandTable(second)))
    }
}

struct ModifierTable {
    let words: [UInt32]
    let computed: [(word: Int, expression: Body)]
}
