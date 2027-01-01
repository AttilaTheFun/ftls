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
    func resolveStatic(_ file: SourceFile, _ value: Index.Owned) throws -> (String, [Binding]) {
        let (tree, fn) = try clientFunction(file)
        guard fn.parameters.isEmpty, fn.result == value.type, fn.name != value.type else {
            throw file.error(fn.offset, "expected a parameterless function returning '\(value.type)'")
        }
        let statements = tree.children(fn.body)
        guard statements.count == 1, var expression = statements.first else {
            throw file.error(Int(tree[fn.body].offset), "expected one static value")
        }
        if tree[expression].kind == .exit, tree.children(expression).count == 1,
           let result = tree.children(expression).first { expression = result }
        let offset = Int(tree[expression].offset)
        guard tree[expression].kind == .member, tree.children(expression).count == 1,
              let owner = tree.children(expression).first, tree[owner].kind == .reference,
              tree.children(owner).isEmpty, tree.text(owner) == value.type,
              let property = value.properties.first(where: { $0.name == tree.text(expression) }) else {
            throw file.error(offset, "expected a supported static let of '\(value.type)'")
        }
        guard let accessor = property.accessor else {
            throw file.error(offset, "'\(value.type).\(property.name)' requires import \(property.module)")
        }
        let bindings = try [accessor, value.copy, value.take, value.destroy].map { symbol in
            guard let signature = base.functions[symbol] else { throw Failure.invalid(symbol) }
            return Binding(symbol: symbol, signature: signature)
        }
        return (fn.name, bindings)
    }
}
#endif
