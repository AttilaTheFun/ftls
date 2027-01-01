import FTLSCore

/// A host can require a versioned, standalone scalar export before replacing
/// a live module. The name is the Wasm export name, e.g. "evaluateV1".
/// No guest import is permitted. Multiple requirements can be registered.
public struct WasmEntryPoint: CompilerPlugin {
    public enum Value: String, Sendable {
        case float = "Float", double = "Double"
        case int32 = "Int32", int64 = "Int64", uint32 = "UInt32", uint64 = "UInt64"
        case bool = "Bool"
    }

    public let name: String
    public let parameters: [Value]
    public let result: Value?

    public init(_ name: String, parameters: [Value], result: Value?) {
        self.name = name
        self.parameters = parameters
        self.result = result
    }

    public func validate(_ context: PluginContext) throws -> Int {
        let file = context.trees.first?.file ?? SourceFile(name: "<module>", source: "")
        guard context.target == .wasm else { throw file.error(0, "WasmEntryPoint requires Wasm output") }
        if let item = context.index.values?.imports.first {
            throw file.error(0, "standalone Wasm entry '\(name)' cannot import '\(item.symbol)'")
        }
        let types = parameters.map(\.rawValue)
        let output = result?.rawValue ?? "Void"
        let expected = "\(name)(\(types.joined(separator: ", "))) -> \(output)"
        var found = false
        for tree in context.trees {
            for fn in tree.functions where fn.kind == .free && fn.name.utf8.elementsEqual(name.utf8) {
                guard !found else { throw tree.file.error(fn.offset, "ambiguous Wasm entry '\(name)'") }
                let inputs = fn.parameters.map { tree.text(tree.children($0).first!) }
                guard !fn.isThrowing, inputs == types, fn.result == output else {
                    throw tree.file.error(fn.offset, "expected nonthrowing Wasm entry '\(expected)'")
                }
                found = true
            }
        }
        // Check both source and lowered signatures. For instance, a record
        // flattened into four floats must not silently replace four scalars.
        guard found, let decl = context.index.declarations.first(where: { $0.symbol.utf8.elementsEqual(name.utf8) }),
              decl.signature.parameters.map(\.spelling) == types, decl.signature.result.spelling == output,
              decl.signature.moreResults.isEmpty else {
            throw file.error(0, "missing Wasm export '\(expected)'")
        }
        return 1
    }

    static let mapExport = "ftls_map1"
    static let memoryExport = "ftls_io1"

    func validateBatch(_ context: PluginContext) throws -> Int {
        let file = context.trees.first?.file ?? SourceFile(name: "<module>", source: "")
        guard (1...16).contains(parameters.count), parameters.allSatisfy({ $0 == .float }),
              result == .float else {
            throw file.error(0, "Wasm batch requires 1...16 Float parameters and a Float result")
        }
        for decl in context.index.declarations where
            decl.symbol == Self.mapExport || decl.symbol == Self.memoryExport {
            throw file.error(0, "reserved Wasm batch export '\(decl.symbol)'")
        }
        return try validate(context)
    }
}
