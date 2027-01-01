#if !os(WASI)
/// A release describes one reviewed ABI. No signature or
/// calling convention is inferred from spelling a Swift name.
struct SDKProfileIndex: Codable, Equatable, Sendable {
    struct Layout: Codable, Equatable, Sendable {
        let name: String
        let size, stride, alignment: Int
        /// Lowered f32 lanes, including explicit zero padding.
        let offsets: [Int?]
    }
    struct Argument: Codable, Equatable, Sendable {
        let label, type: String
    }
    struct Declaration: Codable, Equatable, Sendable {
        let name, symbol, convention, id: String
        let receiver: String?
        let parameters: [Argument]
        let result: String
    }

    /// Every public overload is counted by the offline producer, including
    /// declarations for which we have no lowering. An unknown label set
    /// cannot exclude a candidate (for example, an omitted default).
    struct Overload: Codable, Equatable, Sendable {
        let id: String
        let labels: [String]?
    }
    struct Family: Codable, Equatable, Sendable {
        let name: String
        let receiver: String?
        let count: Int
        let members: [Overload]
    }

    let target, language, abi, module, baseSHA256: String
    let memory, table: String
    let pages, maximumPages, tableStart: Int
    let dataStart, dataBytes: Int
    let layouts: [Layout]
    let declarations: [Declaration]
    let families: [Family]
    var owned: Owned?
    var callbacks: Callbacks?
    var generated: SDKProfileFamilies?
}

/// The host supplies the trusted pin, SHA-256 implementation, canonical
/// index codec and Wasm engine. None of these are application inputs.
struct SDKProfile {
    typealias Index = SDKProfileIndex
    struct Pin: Equatable, Sendable {
        let target, language, abi, baseSHA256, indexSHA256: String

        func fingerprint(sha256: ([UInt8]) throws -> String) rethrows -> String {
            var bytes = WasmBuffer()
            for s in [target, language, abi, baseSHA256, indexSHA256] {
                bytes.unsigned(s.utf8.count)
                bytes.bytes.append(contentsOf: s.utf8)
            }
            return try sha256(bytes.bytes)
        }
    }
    enum Failure: Error, Equatable {
        case mismatch(String), range(String), duplicate(String), invalid(String)
    }

    let index: Index
    let identity: String
    let base: SDKBaseExports
    let layouts: [String: Index.Layout]

    init(pin: Pin, base bytes: [UInt8], index encoded: [UInt8],
         sha256: ([UInt8]) throws -> String,
         decode: ([UInt8]) throws -> Index, encode: (Index) throws -> [UInt8],
         validateBase: ([UInt8]) throws -> Void) throws {
        func check(_ bytes: [UInt8], _ hash: String, _ name: String) throws {
            guard hash.utf8.count == 64,
                  hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  try sha256(bytes) == hash else { throw Failure.mismatch(name) }
        }
        guard bytes.count <= 64 << 20, encoded.count <= 1 << 20 else { throw Failure.range("profile") }
        try check(bytes, pin.baseSHA256, "base SHA-256")
        try check(encoded, pin.indexSHA256, "index SHA-256")
        let idx = try decode(encoded)
        guard try encode(idx) == encoded else { throw Failure.invalid("canonical index") }
        guard pin.target == idx.target, idx.target == "wasm32-unknown-wasip1" else { throw Failure.mismatch("target") }
        guard pin.language == idx.language, idx.language == "6" else { throw Failure.mismatch("language mode") }
        let abi: String
        if idx.generated != nil && idx.abi == "swift-wasm-scene-v1" { abi = idx.abi }
        else if idx.generated != nil { abi = "swift-wasm-families-v1" }
        else if idx.callbacks != nil { abi = "swift-wasm-callback-v1" }
        else if idx.owned == nil { abi = "swift-wasm-f32-v1" }
        else { abi = idx.owned?.method == nil ? "swift-wasm-static-v1" : "swift-wasm-owned-v2" }
        guard pin.abi == idx.abi, idx.abi == abi
        else { throw Failure.mismatch("ABI version") }
        guard idx.baseSHA256 == pin.baseSHA256 else { throw Failure.mismatch("index base SHA-256") }
        try validateBase(bytes)
        let exports = try SDKBaseExports(bytes)
        guard exports.memoryName == idx.memory, exports.pages == idx.pages,
              exports.maximumPages == idx.maximumPages else { throw Failure.mismatch("memory") }
        guard exports.tableName == idx.table, exports.tableStart == idx.tableStart else { throw Failure.mismatch("table") }
        // One fixed scratch region after the initial memory. The host
        // reserves it in this instance's allocator before installing code.
        guard idx.dataBytes > 0, idx.dataBytes <= 65536, idx.dataStart >= 0,
              idx.dataStart % 16 == 0, idx.dataStart <= Int(Int32.max) - idx.dataBytes,
              Int64(idx.dataStart) >= Int64(idx.pages) * 65536,
              Int64(idx.dataStart + idx.dataBytes) <= Int64(idx.maximumPages) * 65536 else {
            throw Failure.range("data")
        }
        guard !idx.module.isEmpty, idx.module.utf8.allSatisfy({ $0 < 128 }),
              idx.declarations.count <= 256, idx.layouts.count <= 128, idx.families.count <= 256 else {
            throw Failure.invalid("index")
        }
        var layouts: [String: Index.Layout] = [:]
        for layout in idx.layouts {
            guard !layout.name.isEmpty, layout.name != "Float" else { throw Failure.invalid(layout.name) }
            guard layouts.updateValue(layout, forKey: layout.name) == nil else {
                throw Failure.duplicate(layout.name)
            }
        }
        var symbols = Set<String>()
        for item in idx.declarations {
            guard symbols.insert(item.symbol).inserted else { throw Failure.duplicate(item.symbol) }
        }
        try idx.owned?.validate(idx, exports)
        try idx.callbacks?.validate(idx, exports)
        try idx.generated?.validate(exports)
        if abi == "swift-wasm-scene-v1" {
            let stringABI = SDKBaseExports.Signature(parameters: [0x7f, 0x7f, 0x7f], results: [])
            guard exports.functions["family_string"] == stringABI else { throw Failure.invalid("string adapter") }
        }
        index = idx
        identity = try pin.fingerprint(sha256: sha256)
        base = exports
        self.layouts = layouts
    }
}

private extension SDKProfileFamilies {
    func validate(_ exports: SDKBaseExports) throws {
        typealias Failure = SDKProfile.Failure
        let valueABI = SDKBaseExports.Signature(parameters: Array(repeating: 0x7f, count: 4), results: [0x7f])
        let callABI = SDKBaseExports.Signature(parameters: Array(repeating: 0x7f, count: 5), results: [])
        guard graph.count == 64, graph.allSatisfy(\.isHexDigit), (1...128).contains(values.count),
              (1...1024).contains(entries.count), exports.functions["family_value"] == valueABI
        else { throw Failure.invalid("generated SDK index") }
        var types = Set<String>(), ids = Set<String>()
        for value in values {
            guard !value.name.isEmpty, !value.id.isEmpty, types.insert(value.name).inserted,
                  ids.insert(value.id).inserted, let layout = value.layout,
                  (1...65536).contains(layout.size), [1, 2, 4, 8, 16].contains(layout.alignment),
                  layout.stride == (layout.size + layout.alignment - 1) / layout.alignment * layout.alignment
            else { throw Failure.invalid(value.name) }
        }
        for (i, e) in entries.enumerated() {
            guard !e.module.isEmpty, !e.id.isEmpty, !e.name.isEmpty,
                  e.symbol == "family_\(i)", exports.functions[e.symbol] == callABI,
                  types.contains(e.result), e.receiver.map(types.contains) ?? true,
                  e.parameters.count <= 8, e.parameters.filter({ $0.type == "() -> [Node]" }).count <= 1
            else { throw Failure.invalid(e.symbol) }
            for p in e.parameters {
                let input = p.type.hasSuffix("?") ? String(p.type.dropLast()) : p.type
                guard !p.label.isEmpty, types.contains(input) || p.type == "() -> [Node]" else {
                    throw Failure.invalid(p.type)
                }
            }
        }
    }
}
#endif
