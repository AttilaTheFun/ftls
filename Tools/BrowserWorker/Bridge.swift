import FTLS

// One synchronous caller per Worker. The host allocates the source bytes
// in this instance and copies the result before the next compile.
@_cdecl("ftls_alloc")
public func allocate(_ count: Int32) -> UnsafeMutablePointer<UInt8> {
    .allocate(capacity: Int(count))
}

@_cdecl("ftls_compile")
public func compile(_ source: UnsafeMutablePointer<UInt8>, _ count: Int32) -> Int32 {
    defer { source.deallocate() }
    let bytes = UnsafeBufferPointer(start: source, count: Int(count))
    do {
        let wasm = try Compiler().compile(String(decoding: bytes, as: UTF8.self), to: .wasm)
        wasm.withUnsafeBufferPointer { send($0.baseAddress!, Int32($0.count)) }
        return 0
    } catch {
        var message = String(describing: error)
        message.withUTF8 { send($0.baseAddress!, Int32($0.count)) }
        return 1
    }
}

@_extern(wasm, module: "ftls", name: "output")
private func send(_ bytes: UnsafePointer<UInt8>, _ count: Int32)
