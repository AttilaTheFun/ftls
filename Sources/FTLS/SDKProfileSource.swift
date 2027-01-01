#if !os(WASI)
@_spi(SDKClients) import FTLSCore

extension SDKProfile {
    enum Operand {
        case input(Int), negated(Int), load(Int), padding
    }

    struct Value {
        let type: String
        let lanes: [Operand]
    }

    struct Call {
        let symbol: String
        let destination: Int
        let operands: [Operand]
    }

    struct Program {
        let name: String
        let inputs: Int
        let calls: [Call]
        let outputs: [Operand]
        let end: Int
    }

    func clientFunction(_ file: SourceFile, sceneGrants: Set<String>? = nil) throws -> (FileTree, Function) {
        guard file.source.utf8.count <= 65536 else { throw file.error(0, "SDK client is too large") }
        let tree = try NativeParser(builderClosures: sceneGrants != nil).parse(file)
        if let sceneGrants {
            let modules = Set(index.generated?.entries.map(\.module) ?? [])
            for node in tree.moduleImports {
                let name = tree.text(node)
                guard sceneGrants.contains(name), modules.contains(name) else {
                    throw file.error(Int(tree[node].offset), "missing SDK grant or module '\(name)'")
                }
            }
        } else if tree.moduleImports.map(tree.text) != [index.module] {
            throw file.error(0, "expected import \(index.module) and one public synchronous function")
        }
        guard !tree.importsFoundation, tree.records.isEmpty, tree.rootClasses.isEmpty,
              tree.publicNominals.isEmpty, tree.privateNominals.isEmpty, tree.publicNamespaces.isEmpty,
              tree.protocols.isEmpty, tree.aliases.isEmpty, tree.enumerations.isEmpty,
              tree.publicExtensions.isEmpty, tree.operators.isEmpty, tree.staticProperties.isEmpty,
              tree.actorNamespaces.isEmpty, tree.constantNamespaces.isEmpty, tree.directives.isEmpty,
              tree.mainActorDeclarations.isEmpty, tree.observationAttributes.isEmpty,
              tree.entryType == nil, tree.restrictions.isEmpty, tree.readWriteProperties.isEmpty,
              tree.textForwards.isEmpty, tree.functions.count == 1, let fn = tree.functions.first,
              sceneGrants != nil || fn.isPublic, fn.kind == .free, fn.owner.isEmpty, !fn.isThrowing, !fn.isAsync,
              fn.mainActorOffset == nil, fn.parameters.count <= 16 else {
            if sceneGrants != nil { throw file.error(0, "expected only SDK imports and one synchronous function") }
            throw file.error(0, "expected import \(index.module) and one public synchronous function")
        }

        return (tree, fn)
    }

    func resolve(_ file: SourceFile) throws -> Program {
        let (tree, fn) = try clientFunction(file)
        func error(_ node: NodeID, _ message: String) -> CompilerDiagnostic {
            file.error(Int(tree[node].offset), message)
        }
        func layout(_ name: String, at node: NodeID) throws -> Index.Layout {
            guard let l = layouts[name], (1...16).contains(l.offsets.count),
                  [4, 8, 16].contains(l.alignment), (4...64).contains(l.size),
                  l.stride == (l.size + l.alignment - 1) / l.alignment * l.alignment,
                  l.offsets.count * 4 == l.size, l.offsets.first == 0,
                  l.offsets.enumerated().allSatisfy({ $0.element == nil || $0.element == $0.offset * 4 })
            else { throw error(node, "missing or unsupported SDK layout for '\(name)'") }
            return l
        }

        var parameters: [String: Value] = [:]
        var inputs = 0
        for id in fn.parameters {
            let children = tree.children(id), name = tree.text(id)
            guard children.count == 1, let type = children.first, tree[type].kind == .reference,
                  tree.children(type).isEmpty, parameters[name] == nil, name != "_" else {
                throw error(id, "expected an unlabeled SDK parameter '\(name)'")
            }
            let typeName = tree.text(type)
            if typeName == "Float" {
                parameters[name] = Value(type: typeName, lanes: [.input(inputs)])
                inputs += 1
            } else {
                let record = try layout(typeName, at: type)
                let lanes: [Operand] = record.offsets.map { offset in
                    guard offset != nil else { return .padding }
                    defer { inputs += 1 }
                    return .input(inputs)
                }
                parameters[name] = Value(type: typeName, lanes: lanes)
            }
        }
        var calls: [Call] = []
        var cursor = index.dataStart
        func expression(_ id: NodeID) throws -> Value {
            switch tree[id].kind {
            case .tryExpr: throw error(id, "unsupported 'try' in SDK expression")
            case .optionalChain: throw error(id, "unsupported optional chaining in SDK expression")
            default: break
            }
            let spelling = tree.text(id)
            var args = tree.children(id)
            if tree[id].kind == .reference, args.isEmpty, let value = parameters[spelling] { return value }
            if tree[id].kind == .prefix, spelling == "-", args.count == 1, let arg = args.first,
               tree[arg].kind == .reference, let value = parameters[tree.text(arg)], value.type == "Float",
               case let .input(i) = value.lanes[0] {
                return Value(type: value.type, lanes: [.negated(i)])
            }
            let name: String, receiver: Value?
            if tree[id].kind == .invoke, let member = args.popFirst(), tree[member].kind == .member,
               tree.children(member).count == 1, let base = tree.children(member).first {
                name = tree.text(member)
                receiver = try expression(base)
            } else if tree[id].kind == .call, parameters[spelling] == nil, fn.name != spelling {
                name = spelling
                receiver = nil
            } else {
                throw error(id, "unsupported SDK expression '\(spelling)'")
            }
            var arguments: [Index.Argument] = [], operands: [Operand] = []
            for arg in args {
                let labeled = tree[arg].kind == .argument
                guard !labeled || tree.children(arg).count == 1 else { throw error(arg, "invalid SDK argument") }
                let value = try expression(labeled ? tree.children(arg).first! : arg)
                arguments.append(.init(label: labeled ? tree.text(arg) : "_", type: value.type))
                operands += value.lanes
            }
            if let receiver { operands += receiver.lanes }
            let matches = index.declarations.filter {
                $0.name == name && $0.receiver == receiver?.type && $0.parameters == arguments
            }
            guard matches.count == 1, let target = matches.first else {
                throw error(id, "no unique SDK declaration for '\(name)'")
            }
            // Exact parameter types are insufficient if the SDK has
            // another callable overload outside this lowering subset.
            let families = index.families.filter { $0.name == name && $0.receiver == receiver?.type }
            let labels = arguments.map(\.label)
            guard families.count == 1, let family = families.first,
                  family.count == family.members.count,
                  family.members.allSatisfy({ $0.labels != nil && !$0.id.isEmpty }),
                  Set(family.members.map(\.id)).count == family.count,
                  family.members.filter({ $0.labels == labels }).map(\.id) == [target.id] else {
                throw error(id, "incomplete or ambiguous SDK overload set for '\(name)'")
            }
            let result = try layout(target.result, at: id)
            guard !target.symbol.isEmpty, target.symbol.utf8.allSatisfy({ $0 >= 33 && $0 < 127 }),
                  target.convention == "indirect-f32-unused-context-error",
                  let signature = base.functions[target.symbol],
                  signature.results.isEmpty, signature.parameters == [0x7f] +
                  Array(repeating: UInt8(0x7d), count: operands.count) + [0x7f, 0x7f] else {
                throw error(id, "unsupported SDK calling convention for '\(name)' (\(target.symbol))")
            }
            let dest = (cursor + result.alignment - 1) / result.alignment * result.alignment
            cursor = dest + result.stride
            guard cursor <= index.dataStart + index.dataBytes, calls.count < 32 else {
                throw error(id, "SDK scratch space exceeded at '\(name)'")
            }
            calls.append(Call(symbol: target.symbol, destination: dest, operands: operands))
            let lanes = result.offsets.map { $0.map { Operand.load(dest + $0) } ?? .padding }
            return Value(type: target.result, lanes: lanes)
        }

        let statements = tree.children(fn.body)
        guard statements.count == 1, var body = statements.first else {
            throw error(statements.first ?? fn.body, "expected a single returned SDK expression")
        }
        if tree[body].kind == .exit, tree.children(body).count == 1, let first = tree.children(body).first {
            body = first
        }
        let value = try expression(body)
        guard !calls.isEmpty, value.type == fn.result else { throw error(body, "expected SDK result '\(fn.result)'") }
        let outputs = value.lanes.filter {
            if case .padding = $0 { return false }
            return true
        }
        return Program(name: fn.name, inputs: inputs, calls: calls, outputs: outputs, end: cursor)
    }
}
#endif
