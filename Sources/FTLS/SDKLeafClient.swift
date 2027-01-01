#if !os(WASI)
import FTLSCore

/// Native experiment for a pinned, offline SDK. Deliberately separate
/// from package selection and the standalone scalar plugin.
private struct SDKLeafClient {
    typealias Index = SDKLeafIndex
    struct Call {
        let name: String
        let inputs: Int
        let target: Index.Function
        let operands: [Int]
    }

    let index: Index
    let file: SourceFile

    func resolve() throws -> [Call] {
        guard file.source.utf8.count <= 65536 else { throw file.error(0, "SDK client is too large") }
        let tree = try NativeParser().parse(file)
        guard tree.moduleImports.count == 1, tree.moduleImports.map(tree.text) == [index.module],
              !tree.importsFoundation, tree.records.isEmpty, tree.rootClasses.isEmpty,
              tree.publicNominals.isEmpty, tree.privateNominals.isEmpty, tree.publicNamespaces.isEmpty,
              tree.protocols.isEmpty, tree.aliases.isEmpty, tree.enumerations.isEmpty,
              tree.publicExtensions.isEmpty, tree.operators.isEmpty, tree.staticProperties.isEmpty,
              tree.actorNamespaces.isEmpty, tree.constantNamespaces.isEmpty, tree.directives.isEmpty,
              tree.mainActorDeclarations.isEmpty, tree.observationAttributes.isEmpty,
              tree.entryType == nil, tree.restrictions.isEmpty, tree.readWriteProperties.isEmpty,
              tree.textForwards.isEmpty, (1...64).contains(tree.functions.count) else {
            throw file.error(0, "expected one SDK import and public synchronous functions")
        }
        var names = Set<String>()
        var result: [Call] = []
        for fn in tree.functions {
            guard fn.isPublic, fn.kind == .free, fn.owner.isEmpty, !fn.isThrowing, !fn.isAsync,
                  names.insert(fn.name).inserted, fn.mainActorOffset == nil else {
                throw file.error(fn.offset, "expected a distinct public synchronous SDK client")
            }
            result.append(try call(fn, tree))
        }
        return result
    }

    private func call(_ fn: Function, _ tree: FileTree) throws -> Call {
        func error(_ node: NodeID, _ message: String) -> CompilerDiagnostic {
            file.error(Int(tree[node].offset), message)
        }
        var parameters: [String: (type: String, start: Int)] = [:]
        var count = 0
        for parameter in fn.parameters {
            let parts = tree.children(parameter)
            let name = tree.text(parameter)
            guard parts.count == 1, let type = parts.first, tree[type].kind == .reference,
                  tree.children(type).isEmpty, name != "_", parameters[name] == nil,
                  let record = index.records.first(where: { $0.name == index.module + "." + tree.text(type) })
            else { throw error(parameter, "expected a distinct unlabeled SDK value parameter") }
            parameters[name] = (record.name, count)
            count += record.size / 8
            guard count <= 32 else { throw error(parameter, "too many SDK input fields") }
        }
        func reference(_ id: NodeID) throws -> (type: String, start: Int) {
            guard tree[id].kind == .reference, tree.children(id).isEmpty,
                  let value = parameters[tree.text(id)] else { throw error(id, "expected a parameter reference") }
            return value
        }
        guard tree.children(fn.body).count == 1, var expr = tree.children(fn.body).first else {
            throw error(fn.body, "expected one returned SDK call")
        }
        if tree[expr].kind == .exit, tree.children(expr).count == 1, let value = tree.children(expr).first {
            expr = value
        }
        var args = tree.children(expr)
        var receiver: (type: String, start: Int)?
        let name: String
        if tree[expr].kind == .invoke, let member = args.popFirst(), tree[member].kind == .member,
           tree.children(member).count == 1, let base = tree.children(member).first {
            receiver = try reference(base)
            name = tree.text(member)
        } else if tree[expr].kind == .call {
            name = tree.text(expr)
            guard parameters[name] == nil, !tree.functions.contains(where: { $0.name == name }) else {
                throw error(expr, "shadowed SDK function '\(name)'")
            }
        } else {
            throw error(expr, "expected a method or free function call")
        }
        var types: [Index.Parameter] = []
        var starts: [Int] = []
        for arg in args {
            let labeled = tree[arg].kind == .argument
            let label = labeled ? tree.text(arg) : "_"
            guard !labeled || tree.children(arg).count == 1 else { throw error(arg, "invalid argument") }
            let value = try reference(labeled ? tree.children(arg).first! : arg)
            types.append(.init(label: label, type: value.type))
            starts.append(value.start)
        }
        let result = fn.result == "Bool" ? "Swift.Bool" : index.module + "." + fn.result
        let matches = index.functions.filter {
            $0.receiver == receiver?.type && $0.name == name && $0.parameters == types && $0.result.type == result
        }
        guard matches.count == 1, let target = matches.first else {
            throw error(expr, "no unique supported SDK overload of '\(name)'")
        }
        let operands = try target.arguments.compactMap { lane -> Int? in
            switch lane.role {
            case .receiver:
                guard let receiver else { throw error(expr, "missing receiver") }
                return try receiver.start + index.position(receiver.type, lane.path)
            case .argument:
                guard let i = lane.argument, starts.indices.contains(i) else { throw error(expr, "invalid parameter") }
                return try starts[i] + index.position(types[i].type, lane.path)
            default: return nil
            }
        }
        return .init(name: fn.name, inputs: count, target: target, operands: operands)
    }

    /// The public harness uses flat doubles and Wasm multi-results. Only
    /// the inner call observes the actual lowered swiftcc signature.
    static func link(_ calls: [Call], bodies: [String: [UInt8]]) throws -> [UInt8] {
        var module = WasmBuffer()
        module.bytes = [0, 97, 115, 109, 1, 0, 0, 0]
        var types = WasmBuffer(), functions = WasmBuffer(), code = WasmBuffer(), exports = WasmBuffer()
        var slots: [String: Int] = [:]
        var leaves: [Index.Function] = []
        for call in calls where slots[call.target.id] == nil {
            slots[call.target.id] = leaves.count
            leaves.append(call.target)
        }
        let total = leaves.count + calls.count
        types.unsigned(total)
        functions.unsigned(total)
        code.unsigned(total)
        exports.unsigned(calls.count)
        for i in 0..<total { functions.unsigned(i) }
        for leaf in leaves {
            guard let body = bodies[leaf.bodySHA256] else { throw Index.Failure.body }
            types.byte(0x60)
            types.unsigned(leaf.arguments.count)
            for lane in leaf.arguments { types.byte(lane.type == "f64" ? 0x7c : 0x7f) }
            types.bytes += leaf.result.kind == .direct ? [1, 0x7f] : [0]
            code.unsigned(body.count)
            code.bytes += body
        }
        var needsMemory = false
        for (i, call) in calls.enumerated() {
            let result = call.target.result
            types.byte(0x60)
            types.unsigned(call.inputs)
            types.bytes += repeatElement(0x7c, count: call.inputs)
            if result.kind == .direct {
                types.bytes += [1, 0x7f]
            } else {
                types.unsigned(result.offsets.count)
                types.bytes += repeatElement(0x7c, count: result.offsets.count)
                needsMemory = true
            }
            exports.unsigned(call.name.utf8.count)
            exports.bytes += call.name.utf8
            exports.byte(0)
            exports.unsigned(leaves.count + i)
            var body = WasmBuffer()
            body.byte(0)
            // One private, aligned result area. Leaves cannot reenter,
            // read memory, retain the pointer or skip any store.
            if result.kind == .lowered { body.bytes += [0x41, 8] }
            for slot in call.operands { body.local(0x20, slot) }
            body.bytes += [0x41, 0, 0x41, 0, 0x10]
            body.unsigned(slots[call.target.id]!)
            for offset in result.offsets {
                body.bytes += [0x41, 8, 0x2b, 3]
                body.unsigned(offset)
            }
            body.byte(0x0b)
            code.chunk(body)
        }
        module.section(1, types)
        module.section(3, functions)
        if needsMemory { module.bytes += [5, 4, 1, 1, 1, 1] }
        module.section(7, exports)
        module.section(10, code)
        return module.bytes
    }
}

/// The host owns the trusted release identity, canonical codec, digest
/// implementation and runtime. None is selected by the app's source.
struct SDKLeafSession {
    typealias Index = SDKLeafIndex
    struct Release {
        let identity: Index.Identity
        let module: String
        let indexSHA256: String
        let features: [String]
    }

    private(set) var active: [UInt8]?
    private var cache: [String: [UInt8]] = [:]

    /// The cache contains only checked SDK code. A failed edit cannot
    /// publish new bytes or change the set retained from the previous edit.
    mutating func activate(
        _ file: SourceFile, release: Release, bytes: [UInt8],
        digest: ([UInt8]) throws -> String,
        decode: ([UInt8]) throws -> Index,
        encode: (Index) throws -> [UInt8],
        load: (String) throws -> [UInt8],
        validateGuest: ([UInt8]) throws -> Void
    ) throws {
        guard bytes.count <= 65536, release.indexSHA256.count == 64,
              try digest(bytes) == release.indexSHA256 else { throw Index.Failure.identity }
        let index = try decode(bytes)
        guard try encode(index) == bytes, index.module == release.module,
              index.identity.features == release.features else { throw Index.Failure.identity }
        try index.validate(identity: release.identity)
        let calls = try SDKLeafClient(index: index, file: file).resolve()
        var staged: [String: [UInt8]] = [:]
        for call in calls {
            let fn = call.target
            let key = fn.bodySHA256
            let body: [UInt8]
            if let known = staged[key] ?? cache[key] {
                body = known
            } else {
                body = try load(key)
                guard body.count <= 4096, try digest(body) == key else { throw Index.Failure.body }
            }
            // Even a cached body must match the new signature and result layout.
            let inputs = fn.arguments.filter { $0.type == "f64" }.count
            try SDKLeafCheck.check(body[...], inputs: inputs, resultFields: fn.result.offsets.count)
            staged[key] = body
        }
        let guest = try SDKLeafClient.link(calls, bodies: staged)
        try validateGuest(guest)
        cache = staged
        active = guest
    }
}
#endif
