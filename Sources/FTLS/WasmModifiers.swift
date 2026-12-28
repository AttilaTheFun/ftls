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

    public init(version: UInt32, module: String, receiver: String, entry: String, methods: [Method],
                floatInputs: [String] = []) {
        self.floatInputs = floatInputs
        self.version = version
        self.module = module
        self.receiver = receiver
        self.entry = entry
        self.methods = methods
    }

    /// Specialize a single modifier chain into a bounded command
    /// buffer. No Swift value or pointer crosses the guest boundary.
    public func compile(_ source: SourceFile, fuel: UInt32 = 1_000_000,
                        parser: any SourceParser = NativeParser()) throws -> [UInt8] {
        let tree = try parser.parse(source)
        func error(_ id: NodeID, _ message: String) -> CompilerDiagnostic {
            source.error(Int(tree[id].offset), message)
        }
        guard floatInputs.count <= 16, Set(floatInputs).count == floatInputs.count,
              floatInputs.allSatisfy({ !$0.isEmpty && $0 != "_" }),
              version != 0, !module.isEmpty, !receiver.isEmpty, !entry.isEmpty,
              (1...128).contains(methods.count), methods.allSatisfy({ method in
                  !method.module.isEmpty && !method.name.isEmpty && method.parameters.count <= 6 &&
                  method.parameters.allSatisfy { !$0.label.isEmpty && $0.label != "_" } &&
                  Set(method.parameters.map(\.label)).count == method.parameters.count
              }) else { throw source.error(0, "invalid modifier interface") }
        let imports = Set(tree.moduleImports.map(tree.text))
        let modules = Set(methods.map(\.module)).union([module])
        for node in tree.moduleImports where !modules.contains(tree.text(node)) {
            throw error(node, "unsupported modifier module '\(tree.text(node))'")
        }
        guard imports.contains(module) else { throw source.error(0, "expected import \(module)") }
        guard !tree.importsFoundation, tree.records.isEmpty, tree.aliases.isEmpty,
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
        var expressions = tree.children(fn.body)
        if expressions.count == 1, let first = expressions.first, tree[first].kind == .exit {
            expressions = tree.children(first)
        }
        guard expressions.count == 1, var base = expressions.first else {
            throw error(fn.body, "expected one modifier expression")
        }
        var chain: [NodeID] = []
        while tree[base].kind == .invoke {
            guard chain.count < 64, let member = tree.children(base).first,
                  tree[member].kind == .member, let parent = tree.children(member).first else {
                throw error(base, "expected a chain of at most 64 method calls")
            }
            chain.append(base)
            base = parent
        }
        guard tree[base].kind == .reference, tree.text(base) == tree.text(parameter) else {
            throw error(base, "expected '\(tree.text(parameter))' as the modifier receiver")
        }
        var computed: [(word: Int, expression: Body)] = []
        var words: [UInt32] = []
        words.reserveCapacity(chain.count * 8)
        for call in chain.reversed() {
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
        return WebAssembly.modifiers(version: version, words: words, fuel: fuel, inputs: inputs.count, computed: computed)
    }
}
