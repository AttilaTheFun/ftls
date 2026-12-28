import FTLS

// One synchronous caller per Worker. The host allocates the source bytes
// in this instance and copies the result before the next compile.
@_cdecl("ftls_alloc")
public func allocate(_ count: Int32) -> UnsafeMutablePointer<UInt8> {
    .allocate(capacity: Int(count))
}

@_cdecl("ftls_compile")
public func compile(_ source: UnsafeMutablePointer<UInt8>, _ count: Int32,
                    _ contractSize: Int32, _ fuel: UInt32) -> Int32 {
    defer { source.deallocate() }
    let bytes = UnsafeBufferPointer(start: source, count: Int(count))
    do {
        var configuration = Configuration(wasmFuel: fuel)
        var plugins: [any CompilerPlugin] = []
        if contractSize > 0 {
            // Host contract follows the exact source bytes in the same allocation.
            let contract = UnsafeBufferPointer(start: source + Int(count), count: Int(contractSize))
            var fields = String(decoding: contract, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
            let batch = fields.first?.isEmpty == true
            if batch { fields.removeFirst() }
            guard fields.count >= 2, !fields[0].isEmpty else { throw ContractError.invalid }
            func type(_ field: Substring) throws -> WasmEntryPoint.Value {
                guard let value = WasmEntryPoint.Value(rawValue: String(field)) else { throw ContractError.invalid }
                return value
            }
            let result = fields[1] == "Void" ? nil : try type(fields[1])
            let entry = WasmEntryPoint(String(fields[0]), parameters: try fields.dropFirst(2).map(type), result: result)
            if batch { configuration.wasmFloatBatch = entry }
            else { plugins.append(entry) }
        }
        let compiler = contractSize == -1 ? Compiler.liveView(configuration: configuration)
            : Compiler(configuration: configuration, plugins: plugins)
        let wasm = try compiler.compile(String(decoding: bytes, as: UTF8.self), to: .wasm)
        wasm.withUnsafeBufferPointer { send($0.baseAddress!, Int32($0.count)) }
        return 0
    } catch {
        var message = String(describing: error)
        message.withUTF8 { send($0.baseAddress!, Int32($0.count)) }
        return 1
    }
}

private enum ContractError: Error { case invalid }

@_extern(wasm, module: "ftls", name: "output")
private func send(_ bytes: UnsafePointer<UInt8>, _ count: Int32)
