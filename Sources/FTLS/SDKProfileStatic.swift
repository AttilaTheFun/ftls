#if !os(WASI)
import FTLSCore

extension SDKProfileIndex {
    /// One opaque nominal per profile. Its base owns all metadata, witnesses
    /// and once tokens. The client only owns the result of a typed copy.
    struct Owned: Codable, Equatable, Sendable {
        struct Property: Codable, Equatable, Sendable {
            let module, name, id: String
            let accessor, storage: String?
        }
        let type, id, metadata, descriptor: String
        let size, stride, alignment: Int
        let copy, take, destroy: String
        let convention: String
        let properties: [Property]
        /// One reviewed nonmutating method (a payload-free case and a Float).
        /// No other overload or default argument is admitted by the producer.
        struct Method: Codable, Equatable, Sendable {
            let id, name, symbol, convention: String
            let enumName, enumID, caseName, caseID: String
            let tag: UInt8
            let label: String
        }
        var method: Method?

        func validate(_ index: SDKProfileIndex, _ base: SDKBaseExports) throws {
            typealias Failure = SDKProfile.Failure
            func symbol(_ text: String) -> Bool {
                !text.isEmpty && text.utf8.allSatisfy { (33...126).contains($0) }
            }
            guard index.layouts.isEmpty, index.declarations.isEmpty, index.families.isEmpty,
                  convention == "static-let-borrowed-address-typed-owned-copy",
                  [4, 8, 16].contains(alignment), (1...65536).contains(size),
                  stride == (size + alignment - 1) / alignment * alignment,
                  2 * stride <= index.dataBytes, symbol(type), symbol(id),
                  let meta = base.globals[metadata], let desc = base.globals[descriptor], meta != desc,
                  (1...256).contains(properties.count) else { throw Failure.invalid("static value") }
            let pair = SDKBaseExports.Signature(parameters: [0x7f, 0x7f], results: [])
            var symbols: Set<String> = [copy, take, destroy]
            guard symbols.count == 3, symbols.allSatisfy(symbol),
                  base.functions[copy] == pair, base.functions[take] == pair,
                  base.functions[destroy] == .init(parameters: [0x7f], results: []) else {
                throw Failure.invalid("value operations")
            }
            var ids: Set<String> = [id], names = Set<String>()
            var globals: Set<Int> = [meta, desc]
            if let m = method {
                guard m.convention == "indirect-owned-tag-f32-guaranteed-self-error",
                      [m.name, m.symbol, m.enumName, m.caseName, m.label].allSatisfy(symbol),
                      [m.id, m.enumID, m.caseID].allSatisfy({ symbol($0) && ids.insert($0).inserted }),
                      symbols.insert(m.symbol).inserted, m.label != "_",
                      base.functions[m.symbol] == .init(parameters: [0x7f,0x7f,0x7d,0x7f,0x7f], results: [])
                else { throw Failure.invalid("owned method") }
            }
            for property in properties {
                guard symbol(property.name), symbol(property.module), symbol(property.id),
                      names.insert(property.name).inserted, ids.insert(property.id).inserted else {
                    throw Failure.invalid("static property identity")
                }
                // Extension names supply diagnostics only. A physical export
                // must never grant a module that the client didn't import.
                if property.module != index.module {
                    guard property.accessor == nil, property.storage == nil else {
                        throw Failure.invalid("extension accessor")
                    }
                    continue
                }
                guard let storage = property.storage, let address = base.globals[storage],
                      globals.insert(address).inserted, let accessor = property.accessor, symbol(accessor),
                      symbols.insert(accessor).inserted,
                      base.functions[accessor] == .init(parameters: [0x7f, 0x7f], results: [0x7f])
                else { throw Failure.invalid("static addressor") }
            }
        }
    }
}

extension SDKProfile {
    struct OwnedCall {
        enum Amount { case input, literal(UInt32) }
        let name: String
        let bindings: [Binding]
        let borrowsInput: Bool
        let amount: Amount?
    }

    func resolveStatic(_ file: SourceFile, _ value: Index.Owned) throws -> OwnedCall {
        let (tree, fn) = try clientFunction(file)
        guard fn.result == value.type, fn.name != value.type, fn.parameters.count <= 2 else {
            throw file.error(fn.offset, "expected a function returning '\(value.type)'")
        }
        var parameters = fn.parameters[...]
        var used = Set<String>()
        func parameter(_ node: NodeID, type: String) throws {
            let name = tree.text(node)
            guard tree[node].kind == .reference, tree.children(node).isEmpty,
                  let p = parameters.popFirst(), tree.text(p) == name, name != "_",
                  used.insert(name).inserted, tree.children(p).count == 1,
                  let t = tree.children(p).first, tree[t].kind == .reference,
                  tree.text(t) == type, tree.children(t).isEmpty else {
                throw file.error(Int(tree[node].offset), "expected an unlabeled '\(type)' input")
            }
        }
        let statements = tree.children(fn.body)
        guard statements.count == 1, var expression = statements.first else {
            throw file.error(Int(tree[fn.body].offset), "expected one static value")
        }
        if tree[expression].kind == .exit, tree.children(expression).count == 1,
           let result = tree.children(expression).first { expression = result }
        var amount: OwnedCall.Amount?
        var method: Index.Owned.Method?
        if tree[expression].kind == .invoke {
            let args = Array(tree.children(expression))
            guard let m = value.method, args.count == 3, tree[args[0]].kind == .member,
                  tree.text(args[0]) == m.name, tree.children(args[0]).count == 1,
                  let receiver = tree.children(args[0]).first, tree[args[1]].kind == .member,
                  tree.children(args[1]).isEmpty, tree.text(args[1]) == m.caseName,
                  tree[args[2]].kind == .argument, tree.text(args[2]) == m.label,
                  tree.children(args[2]).count == 1, let number = tree.children(args[2]).first else {
                throw file.error(Int(tree[expression].offset), "unsupported owned SDK call")
            }
            if tree[receiver].kind == .reference { try parameter(receiver, type: value.type) }
            if tree[number].kind == .reference {
                try parameter(number, type: "Float")
                amount = .input
            } else {
                let text = tree.text(number)
                guard tree[number].kind == .floating, text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
                      let f = tree.floatLiteral(number), f.isFinite else {
                    throw file.error(Int(tree[number].offset), "expected a decimal Float or Float input")
                }
                amount = .literal(f.bitPattern)
            }
            expression = receiver
            method = m
        }
        guard parameters.isEmpty else { throw file.error(fn.offset, "unexpected SDK parameters") }
        let borrowed = method != nil && tree[expression].kind == .reference
        let slots = 2 + (method == nil ? 0 : 1) + (borrowed ? 1 : 0)
        guard slots * value.stride <= index.dataBytes else { throw file.error(fn.offset, "insufficient SDK slots") }
        var symbols = [value.copy, value.take, value.destroy]
        if !borrowed {
            symbols.insert(try addressor(expression, tree, file, value, fn), at: 0)
        }
        if let method { symbols.append(method.symbol) }
        let bindings = try symbols.map { symbol in
            guard let signature = base.functions[symbol] else { throw Failure.invalid(symbol) }
            return Binding(symbol: symbol, signature: signature)
        }
        return OwnedCall(name: fn.name, bindings: bindings, borrowsInput: borrowed, amount: amount)
    }

    private func addressor(_ expression: NodeID, _ tree: FileTree, _ file: SourceFile,
                           _ value: Index.Owned, _ fn: Function) throws -> String {
        let offset = Int(tree[expression].offset)
        guard tree[expression].kind == .member, tree.children(expression).count == 1,
              let owner = tree.children(expression).first, tree[owner].kind == .reference,
              tree.children(owner).isEmpty, tree.text(owner) == value.type,
              !fn.parameters.contains(where: { tree.text($0) == value.type }),
              let property = value.properties.first(where: { $0.name == tree.text(expression) }) else {
            throw file.error(offset, "expected a supported static let of '\(value.type)'")
        }
        guard let accessor = property.accessor else {
            throw file.error(offset, "'\(value.type).\(property.name)' requires import \(property.module)")
        }
        return accessor
    }
}
#endif
