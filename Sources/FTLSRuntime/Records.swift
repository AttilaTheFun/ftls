// One count followed by five UInt32s per coding entry. The offsets
// are relative to the table. Key order can differ from storage order.
private struct CodingEntry {
    let table: UnsafePointer<UInt32>
    let index: Int

    private var flags: UInt32 { table[index] }
    var offset: Int { Int(flags >> 8) }
    var optional: Bool { flags & 1 != 0 }
    var omitted: Bool { flags & 2 != 0 }
    var useDefault: Bool { flags & 4 != 0 }
    var initial: Int? {
        if flags & 8 != 0 { return nil }
        return Int(bitPattern: UInt(table[index + 3]) | (UInt(table[index + 4]) << 32))
    }

    var key: FieldKey {
        let start = Int(table[index + 1]), end = Int(table[index + 2])
        let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(table) + start, count: end - start)
        return FieldKey(stringValue: String(decoding: bytes, as: UTF8.self))
    }
}

private struct FieldKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

// Int? has eight payload bytes and one discriminator. The payload of
// nil and alignment padding in a Swift caller may be uninitialized.
private func optionalInt(_ source: UnsafeRawPointer, _ offset: Int) -> Int? {
    guard source.load(fromByteOffset: offset + 8, as: UInt8.self) == 0 else { return nil }
    return source.load(fromByteOffset: offset, as: Int.self)
}

// No managed fields, so partial initialization on error has no ARC cleanup.
@_silgen_name("ftls1_record_decode")
public func decodeWords(_ decoder: any Decoder, _ destination: UnsafeMutableRawPointer,
                        _ keys: UnsafePointer<UInt32>) throws {
    let container = try decoder.container(keyedBy: FieldKey.self)
    for i in 0..<Int(keys[0]) {
        let entry = CodingEntry(table: keys, index: 1 + i * 5)
        let value: Int?
        if entry.useDefault { value = entry.initial }
        else if entry.optional { value = try container.decodeIfPresent(Int.self, forKey: entry.key) }
        else { value = try container.decode(Int.self, forKey: entry.key) }
        destination.storeBytes(of: value ?? 0, toByteOffset: entry.offset, as: Int.self)
        if entry.optional {
            destination.storeBytes(of: value == nil ? UInt8(1) : 0, toByteOffset: entry.offset + 8, as: UInt8.self)
        }
    }
}

@_silgen_name("ftls1_record_encode")
public func encodeWords(_ encoder: any Encoder, _ source: UnsafeRawPointer,
                        _ keys: UnsafePointer<UInt32>) throws {
    var container = encoder.container(keyedBy: FieldKey.self)
    for i in 0..<Int(keys[0]) {
        let entry = CodingEntry(table: keys, index: 1 + i * 5)
        if entry.omitted { continue }
        if entry.optional {
            try container.encodeIfPresent(optionalInt(source, entry.offset), forKey: entry.key)
        } else {
            try container.encode(source.load(fromByteOffset: entry.offset, as: Int.self), forKey: entry.key)
        }
    }
}

// The low byte is the number of fields. The next byte marks optional
// fields in stored-property order, independent of any CodingKeys.
@_silgen_name("ftls1_record_equal")
public func equalWords(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ shape: Int) -> Bool {
    var offset = 0
    for i in 0..<(shape & 255) {
        if shape & (256 << i) != 0 {
            if optionalInt(lhs, offset) != optionalInt(rhs, offset) { return false }
            offset += 16
        } else {
            if lhs.load(fromByteOffset: offset, as: Int.self) != rhs.load(fromByteOffset: offset, as: Int.self) {
                return false
            }
            offset += 8
        }
    }
    return true
}

@_silgen_name("ftls1_record_hash")
public func hashWords(_ hasher: inout Hasher, _ source: UnsafeRawPointer, _ shape: Int) {
    var offset = 0
    for i in 0..<(shape & 255) {
        if shape & (256 << i) != 0 {
            hasher.combine(optionalInt(source, offset))
            offset += 16
        } else {
            hasher.combine(source.load(fromByteOffset: offset, as: Int.self))
            offset += 8
        }
    }
}

@_silgen_name("ftls1_record_hashValue")
public func hashValueWords(_ source: UnsafeRawPointer, _ shape: Int) -> Int {
    var hasher = Hasher()
    hashWords(&hasher, source, shape)
    return hasher.finalize()
}
