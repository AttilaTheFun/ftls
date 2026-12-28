// The key table begins with a field count, then count + 1 byte offsets
// relative to the table. Decode one key at a time in declaration order.
private struct FieldKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }

    init(_ table: UnsafePointer<UInt32>, _ i: Int) {
        let start = Int(table[1 + i])
        let end = Int(table[2 + i])
        let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(table) + start, count: end - start)
        stringValue = String(decoding: bytes, as: UTF8.self)
    }
}

// The current layout has only Int fields, so partial initialization on
// error never leaves a retained object behind. Decoding must use keys
// even for a single field. Missing and null keys are distinct errors.
@_silgen_name("ftls1_record_decode")
public func decodeWords(_ decoder: any Decoder, _ destination: UnsafeMutableRawPointer,
                        _ keys: UnsafePointer<UInt32>) throws {
    let container = try decoder.container(keyedBy: FieldKey.self)
    for i in 0..<Int(keys[0]) {
        let value = try container.decode(Int.self, forKey: FieldKey(keys, i))
        destination.storeBytes(of: value, toByteOffset: i * MemoryLayout<Int>.stride, as: Int.self)
    }
}

@_silgen_name("ftls1_record_encode")
public func encodeWords(_ encoder: any Encoder, _ source: UnsafeRawPointer,
                        _ keys: UnsafePointer<UInt32>) throws {
    var container = encoder.container(keyedBy: FieldKey.self)
    for i in 0..<Int(keys[0]) {
        let value = source.load(fromByteOffset: i * MemoryLayout<Int>.stride, as: Int.self)
        try container.encode(value, forKey: FieldKey(keys, i))
    }
}

@_silgen_name("ftls1_record_hash")
public func hashWords(_ hasher: inout Hasher, _ source: UnsafeRawPointer, _ count: Int) {
    for i in 0..<count {
        hasher.combine(source.load(fromByteOffset: i * MemoryLayout<Int>.stride, as: Int.self))
    }
}

@_silgen_name("ftls1_record_hashValue")
public func hashValueWords(_ source: UnsafeRawPointer, _ count: Int) -> Int {
    var hasher = Hasher()
    hashWords(&hasher, source, count)
    return hasher.finalize()
}
