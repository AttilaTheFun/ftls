import FTLSCore

/// Native bodies carry relocations relative to their start. A size change
/// elsewhere in the module does not invalidate these cached call sites.
enum EncodedFile: Sendable {
    case wasm([UInt8])
    case arm64([MachineFunction])
}

struct ModuleEncoder: ~Copyable {
    let index: Index
    private var wasm: WebAssembly
    private var native: [MachineFunction] = []

    init(_ index: Index, configuration: Configuration, chunkSize: Int? = nil, wasmHeader: [UInt8]? = nil) {
        self.index = index
        wasm = WebAssembly(index, configuration: configuration, includeHeader: chunkSize == nil, cachedHeader: wasmHeader)
        if index.target != .wasm { native.reserveCapacity(chunkSize ?? index.declarations.count) }
    }

    var wasmHeader: [UInt8] { wasm.header }
    var codeOffset: Int { index.target == .wasm ? wasm.codeOffset : native.count }

    func copyBodies(from offset: Int) -> EncodedFile {
        if index.target == .wasm { return .wasm(wasm.copyBodies(from: offset)) }
        return .arm64(Array(native[offset...]))
    }

    mutating func reuse(_ code: EncodedFile, range: Range<Int>? = nil) {
        switch code {
        case .wasm(let bytes): wasm.reuse(bytes[range ?? bytes.indices])
        case .arm64(let bodies): native.append(contentsOf: bodies[range ?? bodies.indices])
        }
    }

    mutating func append(_ body: borrowing Body, declaration: Declaration, file: SourceFile,
                         wasmCalls: [Int]? = nil) throws {
        switch index.target {
        case .wasm:
            wasm.append(body, parameters: declaration.signature.parameters.count, callSlots: wasmCalls)
        case .arm64(let platform):
            var generator = try ARM64(platform: platform, index: index, declaration: declaration,
                                      file: file, body: body)
            native.append(try generator.generate(body))
        }
    }

    consuming func finishChunk() -> EncodedFile {
        if index.target == .wasm { return .wasm(wasm.finishChunk()) }
        return .arm64(native)
    }

    consuming func linkInput() throws -> [UInt8] {
        try LinkInput.encode(index, native)
    }

    consuming func link(_ entry: String, using linker: inout NativeLinker, metrics: inout Metrics) throws -> [UInt8] {
        try linker.link(index, native, entry: entry, metrics: &metrics)
    }

    consuming func object(_ platform: ARM64Platform, keepOffsets: Bool) throws -> ObjectFile.Image {
        try ObjectFile(index: index, bodies: native).emit(platform, keepOffsets: keepOffsets)
    }

    consuming func finish() throws -> [UInt8] {
        switch index.target {
        case .wasm: return wasm.finish()
        case .arm64(let platform): return try object(platform, keepOffsets: false).bytes
        }
    }
}
