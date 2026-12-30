// One count followed by five UInt32s per coding entry. The offsets
// are relative to the table. Key order can differ from storage order.
private struct CodingEntry {
    let table: UnsafePointer<UInt32>
    let index: Int

    private var flags: UInt32 { table[index] }
    var offset: Int { Int((flags >> 8) & 0xffff) }
    var defaultTag: UInt8 { UInt8(flags >> 24) }
    var optional: Bool { flags & 1 != 0 }
    var omitted: Bool { flags & 2 != 0 }
    var useDefault: Bool { flags & 4 != 0 }
    // Only required String and [String] use this tag for a stored fallback.
    // Copy the value out of the shared storage only on a missing or null key.
    func fallback<T>(_ literal: @autoclosure () -> T) -> T {
        guard defaultTag == 255 else { return literal() }
        let ref = table + index + 4
        let address = UnsafeRawPointer(ref) + Int(Int32(bitPattern: ref.pointee))
        let access = unsafeBitCast(address, to: (@convention(c) () -> UnsafeRawPointer).self)
        return access().assumingMemoryBound(to: T.self).pointee
    }
    var dictionary: Bool { flags & 0xf0 == 0x70 }
    var list: Bool { flags & 48 == 48 }
    var string: Bool { flags & 48 == 16 }
    var embedded: Bool { flags & 0xf0 == 0x60 }
    var date: Bool { flags & 0xf0 == 0xa0 }
    var usesWitness: Bool { dictionary || date || embedded || (string && table[index + 4] == 1) || (enumeration && caseCount == 0) }
    // The relative reference points at the element's Swift metadata.
    // String has a reserved zero offset and needs no relocation.
    var element: Any.Type {
        if dictionary && table[index + 3] == 0 { return [String: String].self }
        let ref = table + index + 3
        let delta = Int(Int32(bitPattern: ref.pointee))
        if delta == 0 { return String.self }
        // Wrappers, arrays and enum witnesses preserve the last word
        // and tag bit 0 of the relative offset. Earlier direct references
        // were word aligned. Clear the tag after sign-extending the offset.
        let target = UnsafeRawPointer(ref) + (delta & ~1)
        let indirect = delta & 1 != 0 || date || (embedded && table[index + 4] == 1)
        let type = unsafeBitCast(indirect ? target.load(as: UnsafeRawPointer.self) : target, to: Any.Type.self)
        if dictionary {
            func map<T>(_ element: T.Type) -> Any.Type { [String: [T]].self }
            return _openExistential(type, do: map)
        }
        return type
    }
    var boolean: Bool { flags & 32 != 0 }
    var enumeration: Bool { flags & 192 == 64 }
    var double: Bool { flags & 192 == 128 }
    var int64: Bool { flags & 192 == 192 }
    var labels: UnsafePointer<UInt32> { table + Int(table[index + 3]) / 4 }
    var caseCount: Int { Int(table[index + 4]) }
    func rawValue(_ source: UnsafeRawPointer) -> String {
        enumRawText(source.load(fromByteOffset: offset, as: UInt8.self), labels)
    }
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

private func optionalDouble(_ source: UnsafeRawPointer, _ offset: Int) -> Double? {
    guard source.load(fromByteOffset: offset + 8, as: UInt8.self) == 0 else { return nil }
    return source.load(fromByteOffset: offset, as: Double.self)
}

// Require a runtime that understands addressor references in the coding table.
@_silgen_name("ftls1_record_decodeStored")
public func decodeStoredWords(_ decoder: consuming any Decoder, _ destination: UnsafeMutableRawPointer,
                              _ keys: UnsafePointer<UInt32>) throws {
    try decodeWords(decoder, destination, keys)
}

// On failure destroy only initialized managed fields, in reverse
// coding order. CodingKeys may name fields in a different order from storage.
@_silgen_name("ftls1_record_decode")
public func decodeWords(_ decoder: consuming any Decoder, _ destination: UnsafeMutableRawPointer,
                        _ keys: UnsafePointer<UInt32>) throws {
    let container = try decoder.container(keyedBy: FieldKey.self)
    var completed = 0
    defer {
        if completed != Int(keys[0]) {
            for i in (0..<completed).reversed() {
                let entry = CodingEntry(table: keys, index: 1 + i * 5)
                if entry.list && entry.optional {
                    (destination + entry.offset).assumingMemoryBound(to: AnyObject?.self).deinitialize(count: 1)
                } else if entry.list {
                    (destination + entry.offset).assumingMemoryBound(to: AnyObject.self).deinitialize(count: 1)
                } else if entry.embedded {
                    func destroy<T>(_ type: T.Type) {
                        let field = destination + entry.offset
                        if entry.optional { field.assumingMemoryBound(to: T?.self).deinitialize(count: 1) }
                        else { field.assumingMemoryBound(to: T.self).deinitialize(count: 1) }
                    }
                    _openExistential(entry.element, do: destroy)
                } else if entry.string && entry.optional {
                    (destination + entry.offset).assumingMemoryBound(to: String?.self).deinitialize(count: 1)
                } else if entry.string {
                    (destination + entry.offset).assumingMemoryBound(to: String.self).deinitialize(count: 1)
                }
            }
        }
    }
    for i in 0..<Int(keys[0]) {
        let entry = CodingEntry(table: keys, index: 1 + i * 5)
        if entry.list && !entry.dictionary {
            func decode<T: Decodable>(_ element: T.Type) throws {
                if entry.optional {
                    let array = try container.decodeIfPresent([T].self, forKey: entry.key)
                    (destination + entry.offset).initializeMemory(as: [T]?.self, to: array)
                    return
                }
                let array = entry.useDefault ? try container.decodeIfPresent([T].self, forKey: entry.key) ?? entry.fallback([])
                                             : try container.decode([T].self, forKey: entry.key)
                (destination + entry.offset).initializeMemory(as: [T].self, to: array)
            }
            try _openExistential(entry.element as! any Decodable.Type, do: decode)
            completed += 1
            continue
        }
        if entry.usesWitness {
            func decode<T: Decodable>(_ type: T.Type) throws {
                if entry.optional {
                    let value: T?
                    switch entry.defaultTag {
                    case 1: value = nil
                    case 2: value = try? container.decodeIfPresent(type, forKey: entry.key)
                    default: value = try container.decodeIfPresent(type, forKey: entry.key)
                    }
                    (destination + entry.offset).initializeMemory(as: T?.self, to: value)
                } else if entry.enumeration && entry.useDefault {
                    if let value = try container.decodeIfPresent(type, forKey: entry.key) {
                        (destination + entry.offset).initializeMemory(as: T.self, to: value)
                    } else {
                        destination.storeBytes(of: entry.defaultTag, toByteOffset: entry.offset, as: UInt8.self)
                    }
                } else {
                    let value = try container.decode(type, forKey: entry.key)
                    (destination + entry.offset).initializeMemory(as: T.self, to: value)
                }
            }
            try _openExistential(entry.element as! any Decodable.Type, do: decode)
            completed += 1
            continue
        }
        if entry.string && entry.optional {
            let string = try container.decodeIfPresent(String.self, forKey: entry.key)
            (destination + entry.offset).initializeMemory(as: String?.self, to: string)
            completed += 1
            continue
        }
        if entry.string {
            let string = entry.useDefault ? try container.decodeIfPresent(String.self, forKey: entry.key)
                                              ?? entry.fallback(entry.defaultTag == 0 ? "" : String(Unicode.Scalar(entry.defaultTag)))
                                          : try container.decode(String.self, forKey: entry.key)
            (destination + entry.offset).initializeMemory(as: String.self, to: string)
            completed += 1
            continue
        }
        if entry.enumeration {
            let input = entry.optional || entry.useDefault ? try container.decodeIfPresent(String.self, forKey: entry.key)
                                       : try container.decode(String.self, forKey: entry.key)
            guard let raw = input else {
                destination.storeBytes(of: entry.useDefault ? entry.defaultTag : UInt8(entry.caseCount), toByteOffset: entry.offset, as: UInt8.self)
                completed += 1
                continue
            }
            let tag = enumLookup(raw, entry.labels, entry.caseCount)
            guard tag < entry.caseCount else {
                throw DecodingError.dataCorruptedError(forKey: entry.key, in: container,
                                                       debugDescription: "Invalid enum raw value: \(raw)")
            }
            destination.storeBytes(of: UInt8(tag), toByteOffset: entry.offset, as: UInt8.self)
            completed += 1
            continue
        }
        if entry.boolean && entry.optional {
            var value = entry.defaultTag == 1 ? nil : try container.decodeIfPresent(Bool.self, forKey: entry.key)
            if entry.defaultTag == 3 && value == false { value = nil }
            (destination + entry.offset).initializeMemory(as: Bool?.self, to: value)
            completed += 1
            continue
        }
        if entry.boolean {
            let flag = entry.useDefault ? try container.decodeIfPresent(Bool.self, forKey: entry.key) ?? (entry.defaultTag != 0)
                                       : try container.decode(Bool.self, forKey: entry.key)
            destination.storeBytes(of: flag, toByteOffset: entry.offset, as: Bool.self)
            completed += 1
            continue
        }
        if entry.double && !entry.optional {
            let value = entry.useDefault ? try container.decodeIfPresent(Double.self, forKey: entry.key) ?? 0
                                        : try container.decode(Double.self, forKey: entry.key)
            destination.storeBytes(of: value, toByteOffset: entry.offset, as: Double.self)
            completed += 1
            continue
        }
        if entry.double {
            let value = try container.decodeIfPresent(Double.self, forKey: entry.key)
            destination.storeBytes(of: value ?? 0, toByteOffset: entry.offset, as: Double.self)
            destination.storeBytes(of: value == nil ? UInt8(1) : 0, toByteOffset: entry.offset + 8, as: UInt8.self)
            completed += 1
            continue
        }
        if entry.int64 && entry.optional {
            let value = try container.decodeIfPresent(Int64.self, forKey: entry.key)
            (destination + entry.offset).initializeMemory(as: Int64?.self, to: value)
            completed += 1
            continue
        }
        if entry.int64 {
            let value = try container.decode(Int64.self, forKey: entry.key)
            destination.storeBytes(of: value, toByteOffset: entry.offset, as: Int64.self)
            completed += 1
            continue
        }
        let value: Int?
        if entry.useDefault && entry.defaultTag == 1 { value = try container.decodeIfPresent(Int.self, forKey: entry.key) ?? 0 }
        else if entry.useDefault { value = entry.initial }
        else if entry.optional { value = try container.decodeIfPresent(Int.self, forKey: entry.key) }
        else { value = try container.decode(Int.self, forKey: entry.key) }
        completed += 1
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
        if entry.list && !entry.dictionary {
            func encode<T: Encodable>(_ element: T.Type) throws {
                if entry.optional {
                    let array = (source + entry.offset).assumingMemoryBound(to: [T]?.self).pointee
                    try container.encodeIfPresent(array, forKey: entry.key)
                    return
                }
                let array = (source + entry.offset).assumingMemoryBound(to: [T].self).pointee
                try container.encode(array, forKey: entry.key)
            }
            try _openExistential(entry.element as! any Encodable.Type, do: encode)
        } else if entry.usesWitness {
            func encode<T: Encodable>(_ type: T.Type) throws {
                let field = source + entry.offset
                if entry.optional {
                    try container.encodeIfPresent(field.assumingMemoryBound(to: T?.self).pointee, forKey: entry.key)
                } else {
                    try container.encode(field.assumingMemoryBound(to: T.self).pointee, forKey: entry.key)
                }
            }
            try _openExistential(entry.element as! any Encodable.Type, do: encode)
        } else if entry.string && entry.optional {
            let string = (source + entry.offset).assumingMemoryBound(to: String?.self).pointee
            try container.encodeIfPresent(string, forKey: entry.key)
        } else if entry.string {
            try container.encode((source + entry.offset).assumingMemoryBound(to: String.self).pointee, forKey: entry.key)
        } else if entry.enumeration {
            if !entry.optional || Int(source.load(fromByteOffset: entry.offset, as: UInt8.self)) < entry.caseCount {
                try container.encode(entry.rawValue(source), forKey: entry.key)
            }
        } else if entry.boolean && entry.optional {
            try container.encodeIfPresent((source + entry.offset).assumingMemoryBound(to: Bool?.self).pointee, forKey: entry.key)
        } else if entry.boolean {
            try container.encode(source.load(fromByteOffset: entry.offset, as: Bool.self), forKey: entry.key)
        } else if entry.double && !entry.optional {
            try container.encode(source.load(fromByteOffset: entry.offset, as: Double.self), forKey: entry.key)
        } else if entry.double {
            try container.encodeIfPresent(optionalDouble(source, entry.offset), forKey: entry.key)
        } else if entry.int64 && entry.optional {
            try container.encodeIfPresent((source + entry.offset).assumingMemoryBound(to: Int64?.self).pointee, forKey: entry.key)
        } else if entry.int64 {
            try container.encode(source.load(fromByteOffset: entry.offset, as: Int64.self), forKey: entry.key)
        } else if entry.optional {
            try container.encodeIfPresent(optionalInt(source, entry.offset), forKey: entry.key)
        } else {
            try container.encode(source.load(fromByteOffset: entry.offset, as: Int.self), forKey: entry.key)
        }
    }
}

// The four nibbles of WordRecord.shape are the count and three masks in
// stored-property order. Int? and String each use one more aligned word.
private struct RecordShape {
    let bits: Int
    // A complemented address distinguishes an out-of-line table from
    // the positive bit layouts. The header holds count, then total size.
    private var table: UnsafePointer<UInt32>? {
        bits < 0 ? UnsafePointer<UInt32>(bitPattern: ~bits) : nil
    }
    var count: Int { table.map { Int($0[0]) } ?? (bits & 15) }
    // Larger managed layouts use three full bytes of masks. String?
    // shares String's width and has a null object word when absent.
    var extended: Bool { bits > 0xffff }
    var packed: Bool { bits < 0 || bits & (1 << 62) != 0 }
    func code(_ i: Int) -> Int {
        if let table { return Int(table[2 + i] & 255) }
        return (bits >> (4 + i * 4)) & 15
    }
    // A child shape follows the parent codes, either inline or in
    // a pair of 32-bit words indexed by the parent field.
    func inlineWords(_ i: Int) -> Int {
        guard packed else { return 0 }
        let kind = code(i)
        return (11...13).contains(kind) ? kind - 10 : 0
    }
    func child(_ i: Int) -> RecordShape? {
        guard packed else { return nil }
        if let table, code(i) == 15 || code(i) == 16 {
            // Offsets are relative to the containing table in UInt32 units.
            let start = Int(table[2 + count + i * 2])
            return RecordShape(bits: ~Int(bitPattern: table + start))
        }
        guard code(i) == 8 else { return nil }
        if let table {
            let start = 2 + count + i * 2
            return RecordShape(bits: Int(table[start]) | (Int(table[start + 1]) << 32))
        }
        return RecordShape(bits: (1 << 62) | ((bits & ~(1 << 62)) >> (4 + count * 4)))
    }
    var spareOffset: Int? {
        guard let i = (0..<count).first(where: { code($0) == 4 || code($0) == 7 || code($0) == 15 }) else { return nil }
        if code(i) == 15 { return child(i)?.spareOffset.map { offset(i) + $0 } }
        return offset(i) + (string(i) ? 8 : 0)
    }
    private var flagSpare: Bool { table != nil && code(0) == 18 }
    var optionalSize: Int { size + (spareOffset == nil && !flagSpare ? 1 : 0) }
    func present(_ field: UnsafeRawPointer) -> Bool {
        if flagSpare { return field.load(as: UInt8.self) != 2 }
        if let spareOffset { return field.load(fromByteOffset: spareOffset, as: UInt.self) != 0 }
        return field.load(fromByteOffset: size, as: UInt8.self) == 0
    }
    func setPresence(_ field: UnsafeMutableRawPointer, _ present: Bool) {
        if flagSpare {
            if !present {
                field.initializeMemory(as: UInt8.self, repeating: 0, count: size)
                field.storeBytes(of: UInt8(2), as: UInt8.self)
            }
            return
        }
        if let spareOffset {
            if !present { field.storeBytes(of: 0 as UInt, toByteOffset: spareOffset, as: UInt.self) }
        } else {
            // With no spare inhabitants Swift encodes the empty case index
            // in the payload's low bytes as well as the trailing tag.
            if !present { field.initializeMemory(as: UInt8.self, repeating: 0, count: size) }
            field.storeBytes(of: present ? UInt8(0) : UInt8(1), toByteOffset: size, as: UInt8.self)
        }
    }
    var lanes: Int {
        var result = 0
        for i in 0..<count {
            if let nested = child(i) { result += nested.lanes + (code(i) == 15 ? 0 : 1) }
            else if code(i) == 17 { result += 10 }
            else if nullableString(i) { result += 3 }
            else if string(i) || optional(i) || optionalList(i) || code(i) == 9 || code(i) == 14 { result += 2 }
            else { result += 1 + inlineWords(i) }
        }
        return result
    }
    func list(_ i: Int) -> Bool { packed && (code(i) == 7 || code(i) == 10) }
    func optionalList(_ i: Int) -> Bool { packed && code(i) == 10 }
    func real(_ i: Int) -> Bool { packed ? code(i) == 2 : bits & (1 << (32 + i)) != 0 }
    func nilTag(_ i: Int, spare: Int) -> UInt? {
        if code(i) == 9 { return 2 }
        if code(i) == 14, let table { return UInt(table[2 + i] >> 24) }
        return spare >> 16 == i + 1 ? UInt(spare & 65535) : nil
    }
    func byte(_ i: Int) -> Bool { packed ? code(i) == 1 || code(i) == 9 || code(i) == 14 || code(i) == 18 : bits & ((extended ? 256 : 16) << i) != 0 }
    func optional(_ i: Int) -> Bool { packed ? code(i) == 3 || code(i) == 6 : !extended && bits & (256 << i) != 0 && !byte(i) }
    func string(_ i: Int) -> Bool { packed ? code(i) == 4 || code(i) == 5 : bits & ((extended ? 65536 : 4096) << i) != 0 }
    func nullableString(_ i: Int) -> Bool { packed ? code(i) == 5 : bits & (1 << (24 + i)) != 0 }
    func offset(_ i: Int) -> Int {
        if let table { return i == count ? Int(table[1]) : Int((table[2 + i] >> 8) & 65535) }
        if packed {
            var end = 0
            for j in 0..<i {
                if !byte(j) { end = (end + 7) & ~7 }
                if inlineWords(j) > 0 { end += 8 * inlineWords(j) + 1; continue }
                end += byte(j) ? 1 : string(j) ? 16 : optional(j) ? 9 : child(j)?.optionalSize ?? 8
            }
            return i == count || byte(i) ? end : (end + 7) & ~7
        }
        let wide = extended ? bits >> 16 : ((bits >> 8) & ~(bits >> 4)) | (bits >> 12)
        return (i + (wide & ((1 << i) - 1)).nonzeroBitCount) * 8
    }
    var size: Int { packed ? offset(count) : offset(count) - (byte(count - 1) || optional(count - 1) ? 7 : 0) }
}

@_silgen_name("ftls1_record_equal")
public func equalWords(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ shape: Int) -> Bool {
    equalFields(lhs, rhs, shape, nil)
}

@_silgen_name("ftls1_record_equalLists")
public func equalLists(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ shape: Int,
                       _ keys: UnsafePointer<UInt32>) -> Bool {
    equalFields(lhs, rhs, shape, keys)
}

@_silgen_name("ftls1_record_equalPacked")
public func equalPackedFields(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ shape: Int, _ type: Any.Type) -> Bool {
    equalFields(a, b, shape, nil, type)
}

@_silgen_name("ftls1_record_equalPackedWithKeys")
public func equalPackedWithKeys(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ shape: Int,
                                _ type: Any.Type, _ keys: UnsafePointer<UInt32>) -> Bool {
    equalFields(a, b, shape, keys, type)
}

private func equalFields(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ shape: Int,
                         _ keys: UnsafePointer<UInt32>?, _ packedType: Any.Type? = nil) -> Bool {
    let layout = RecordShape(bits: shape)
    for i in 0..<layout.count {
        let offset = layout.offset(i)
        if layout.code(i) == 17 {
            if !equalPacked(lhs + offset, rhs + offset, packedType!) { return false }
        } else if layout.child(i) != nil || layout.inlineWords(i) > 0 {
            let entry = CodingEntry(table: keys!, index: 1 + i * 5)
            func equal<T: Equatable>(_ type: T.Type) -> Bool {
                if !entry.optional {
                    return (lhs + offset).assumingMemoryBound(to: T.self).pointee ==
                        (rhs + offset).assumingMemoryBound(to: T.self).pointee
                }
                return (lhs + offset).assumingMemoryBound(to: T?.self).pointee ==
                    (rhs + offset).assumingMemoryBound(to: T?.self).pointee
            }
            if !_openExistential(entry.element as! any Equatable.Type, do: equal) { return false }
        } else if layout.list(i) {
            let entry = CodingEntry(table: keys!, index: 1 + i * 5)
            if entry.dictionary {
                func equalMap<T: Equatable>(_ type: T.Type) -> Bool {
                    if entry.optional {
                        return (lhs + offset).assumingMemoryBound(to: T?.self).pointee ==
                            (rhs + offset).assumingMemoryBound(to: T?.self).pointee
                    }
                    return (lhs + offset).assumingMemoryBound(to: T.self).pointee ==
                        (rhs + offset).assumingMemoryBound(to: T.self).pointee
                }
                if !_openExistential(entry.element as! any Equatable.Type, do: equalMap) { return false }
                continue
            }
            func equal<T: Equatable>(_ element: T.Type) -> Bool {
                if entry.optional {
                    return (lhs + offset).assumingMemoryBound(to: [T]?.self).pointee ==
                        (rhs + offset).assumingMemoryBound(to: [T]?.self).pointee
                }
                return (lhs + offset).assumingMemoryBound(to: [T].self).pointee ==
                    (rhs + offset).assumingMemoryBound(to: [T].self).pointee
            }
            if !_openExistential(entry.element as! any Equatable.Type, do: equal) { return false }
        } else if layout.nullableString(i) {
            if (lhs + offset).assumingMemoryBound(to: String?.self).pointee !=
                (rhs + offset).assumingMemoryBound(to: String?.self).pointee { return false }
        } else if layout.string(i) {
            if (lhs + offset).assumingMemoryBound(to: String.self).pointee !=
                (rhs + offset).assumingMemoryBound(to: String.self).pointee { return false }
        } else if layout.real(i) {
            if lhs.load(fromByteOffset: offset, as: Double.self) != rhs.load(fromByteOffset: offset, as: Double.self) {
                return false
            }
        } else if layout.packed && layout.code(i) == 3 {
            if optionalDouble(lhs, offset) != optionalDouble(rhs, offset) { return false }
        } else if layout.optional(i) {
            if optionalInt(lhs, offset) != optionalInt(rhs, offset) { return false }
        } else if layout.byte(i) {
            if lhs.load(fromByteOffset: offset, as: UInt8.self) != rhs.load(fromByteOffset: offset, as: UInt8.self) {
                return false
            }
        } else {
            if lhs.load(fromByteOffset: offset, as: Int.self) != rhs.load(fromByteOffset: offset, as: Int.self) {
                return false
            }
        }
    }
    return true
}

// These records end in Double?. Floating-point equality distinguishes
// NaNs even for identical payloads and equates the two signs of zero.
@_silgen_name("ftls1_record_numericEqual")
public func equalNumeric(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ shape: Int) -> Bool {
    let end = (RecordShape(bits: shape).count - 1) * 8
    for offset in stride(from: 0, to: end, by: 8) {
        if lhs.load(fromByteOffset: offset, as: Int64.self) != rhs.load(fromByteOffset: offset, as: Int64.self) {
            return false
        }
    }
    return optionalDouble(lhs, end) == optionalDouble(rhs, end)
}

@_silgen_name("ftls1_record_hash")
public func hashWords(_ hasher: inout Hasher, _ source: UnsafeRawPointer, _ shape: Int) {
    let layout = RecordShape(bits: shape)
    for i in 0..<layout.count {
        let offset = layout.offset(i)
        if layout.nullableString(i) {
            hasher.combine((source + offset).assumingMemoryBound(to: String?.self).pointee)
        } else if layout.string(i) {
            hasher.combine((source + offset).assumingMemoryBound(to: String.self).pointee)
        } else if layout.real(i) {
            hasher.combine(source.load(fromByteOffset: offset, as: Double.self))
        } else if layout.packed && layout.code(i) == 3 {
            hasher.combine(optionalDouble(source, offset))
        } else if layout.optional(i) {
            hasher.combine(optionalInt(source, offset))
        } else if layout.byte(i) {
            hasher.combine(source.load(fromByteOffset: offset, as: Bool.self))
        } else {
            hasher.combine(source.load(fromByteOffset: offset, as: Int.self))
        }
    }
}

@_silgen_name("ftls1_record_hashValue")
public func hashValueWords(_ source: UnsafeRawPointer, _ shape: Int) -> Int {
    var hasher = Hasher()
    hashWords(&hasher, source, shape)
    return hasher.finalize()
}

// For records with a nested enum the emitted coding order is the field
// order. Hash the wire spelling as Swift's RawRepresentable default does.
@_silgen_name("ftls1_record_keyedHash")
public func hashKeyed(_ hasher: inout Hasher, _ source: UnsafeRawPointer, _ keys: UnsafePointer<UInt32>) {
    for i in 0..<Int(keys[0]) {
        let entry = CodingEntry(table: keys, index: 1 + i * 5)
        if entry.list && !entry.dictionary {
            func combine<T: Hashable>(_ element: T.Type) {
                if entry.optional {
                    hasher.combine((source + entry.offset).assumingMemoryBound(to: [T]?.self).pointee)
                    return
                }
                hasher.combine((source + entry.offset).assumingMemoryBound(to: [T].self).pointee)
            }
            _openExistential(entry.element as! any Hashable.Type, do: combine)
        } else if entry.embedded || entry.dictionary {
            func combine<T: Hashable>(_ type: T.Type) {
                let field = source + entry.offset
                if entry.optional { hasher.combine(field.assumingMemoryBound(to: T?.self).pointee) }
                else { hasher.combine(field.assumingMemoryBound(to: T.self).pointee) }
            }
            _openExistential(entry.element as! any Hashable.Type, do: combine)
        } else if entry.date || (entry.enumeration && entry.usesWitness) {
            func combine<T: Hashable>(_ type: T.Type) {
                let field = source + entry.offset
                if entry.optional { hasher.combine(field.assumingMemoryBound(to: T?.self).pointee) }
                else { hasher.combine(field.assumingMemoryBound(to: T.self).pointee) }
            }
            _openExistential(entry.element as! any Hashable.Type, do: combine)
        } else if entry.enumeration {
            if entry.optional {
                let tag = Int(source.load(fromByteOffset: entry.offset, as: UInt8.self))
                hasher.combine(tag < entry.caseCount ? entry.rawValue(source) : nil)
            } else { hasher.combine(entry.rawValue(source)) }
        } else if entry.string && entry.optional {
            hasher.combine((source + entry.offset).assumingMemoryBound(to: String?.self).pointee)
        } else if entry.string {
            hasher.combine((source + entry.offset).assumingMemoryBound(to: String.self).pointee)
        } else if entry.double && !entry.optional {
            hasher.combine(source.load(fromByteOffset: entry.offset, as: Double.self))
        } else if entry.double {
            hasher.combine(optionalDouble(source, entry.offset))
        } else if entry.int64 && entry.optional {
            hasher.combine((source + entry.offset).assumingMemoryBound(to: Int64?.self).pointee)
        } else if entry.int64 {
            hasher.combine(source.load(fromByteOffset: entry.offset, as: Int64.self))
        } else if entry.boolean && entry.optional {
            hasher.combine((source + entry.offset).assumingMemoryBound(to: Bool?.self).pointee)
        } else if entry.boolean {
            hasher.combine(source.load(fromByteOffset: entry.offset, as: Bool.self))
        } else {
            hasher.combine(source.load(fromByteOffset: entry.offset, as: Int.self))
        }
    }
}

@_silgen_name("ftls1_record_keyedHashValue")
public func hashKeyedValue(_ source: UnsafeRawPointer, _ keys: UnsafePointer<UInt32>) -> Int {
    var hasher = Hasher()
    hashKeyed(&hasher, source, keys)
    return hasher.finalize()
}

// Swift setters consume their new value. A getter uses ftls1_string_copy.
@_silgen_name("ftls1_record_setString")
public func setRecordString(_ newValue: consuming String, _ field: UnsafeMutablePointer<String>) {
    field.pointee = newValue
}

@_silgen_name("ftls1_record_getOptionalString")
public func getOptionalString(_ field: UnsafePointer<String?>) -> String? { field.pointee }

@_silgen_name("ftls1_record_setOptionalString")
public func setOptionalString(_ newValue: consuming String?, _ field: UnsafeMutablePointer<String?>) {
    field.pointee = newValue
}

// These are value witness entry points for nontrivial indirect records.
// The emitter supplies the shape in place of the metadata argument.
@_cdecl("ftls1_record_destroy")
public func destroyRecord(_ value: UnsafeMutableRawPointer, _ shape: Int) {
    let layout = RecordShape(bits: shape)
    for i in 0..<layout.count {
        let offset = layout.offset(i)
        if let child = layout.child(i) {
            if layout.code(i) == 15 || child.present(value + offset) { destroyRecord(value + offset, child.bits) }
        } else if layout.code(i) == 17 {
            destroyPacked(value + offset)
        } else if layout.optionalList(i) {
            (value + offset).assumingMemoryBound(to: AnyObject?.self).deinitialize(count: 1)
        } else if layout.list(i) {
            (value + offset).assumingMemoryBound(to: AnyObject.self).deinitialize(count: 1)
        } else if layout.nullableString(i) {
            (value + offset).assumingMemoryBound(to: String?.self).deinitialize(count: 1)
        } else if layout.string(i) {
            (value + offset).assumingMemoryBound(to: String.self).deinitialize(count: 1)
        }
    }
}

@_cdecl("ftls1_record_copy")
public func copyRecord(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                       _ shape: Int) -> UnsafeMutableRawPointer {
    let layout = RecordShape(bits: shape)
    for i in 0..<layout.count {
        let offset = layout.offset(i)
        if let child = layout.child(i) {
            let present = layout.code(i) == 15 || child.present(source + offset)
            if layout.code(i) != 15 { child.setPresence(destination + offset, present) }
            if present { _ = copyRecord(destination + offset, source + offset, child.bits) }
        } else if layout.code(i) == 17 {
            _ = copyPacked(destination + offset, source + offset)
        } else if layout.optionalList(i) {
            let field = (source + offset).assumingMemoryBound(to: AnyObject?.self)
            (destination + offset).initializeMemory(as: AnyObject?.self, to: field.pointee)
        } else if layout.list(i) {
            let field = (source + offset).assumingMemoryBound(to: AnyObject.self)
            (destination + offset).initializeMemory(as: AnyObject.self, to: field.pointee)
        } else if layout.nullableString(i) {
            let field = (source + offset).assumingMemoryBound(to: String?.self)
            (destination + offset).initializeMemory(as: String?.self, to: field.pointee)
        } else if layout.string(i) {
            let field = (source + offset).assumingMemoryBound(to: String.self)
            (destination + offset).initializeMemory(as: String.self, to: field.pointee)
        } else if layout.inlineWords(i) > 0 {
            (destination + offset).copyMemory(from: source + offset, byteCount: 8 * layout.inlineWords(i) + 1)
        } else if layout.optional(i) {
            (destination + offset).copyMemory(from: source + offset, byteCount: 9)
        } else if layout.byte(i) {
            destination.storeBytes(of: source.load(fromByteOffset: offset, as: UInt8.self),
                                   toByteOffset: offset, as: UInt8.self)
        } else {
            destination.storeBytes(of: source.load(fromByteOffset: offset, as: Int.self),
                                   toByteOffset: offset, as: Int.self)
        }
    }
    return destination
}

@_cdecl("ftls1_record_assign")
public func assignRecord(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                         _ shape: Int) -> UnsafeMutableRawPointer {
    if UnsafeRawPointer(destination) == source { return destination }
    destroyRecord(destination, shape)
    return copyRecord(destination, source, shape)
}

@_cdecl("ftls1_record_takeAssign")
public func takeAssignRecord(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                             _ shape: Int) -> UnsafeMutableRawPointer {
    if UnsafeRawPointer(destination) != source {
        destroyRecord(destination, shape)
        destination.copyMemory(from: source, byteCount: RecordShape(bits: shape).size)
    }
    return destination
}

// T is the emitted Swift record. Transfer the owned copy returned by
// Array.subscript to FTLS's private lanes, without an intermediate box.
// Optional discriminators precede payloads in the private convention.
@_silgen_name("ftls1_record_at")
public func readRecord<T>(_ list: [T], _ index: Int, _ shape: Int, _ spare: Int,
                          _ output: UnsafeMutablePointer<UInt>) {
    let layout = RecordShape(bits: shape)
    precondition(MemoryLayout<T>.size == layout.size)
    withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { storage in
        storage.initializeElement(at: 0, to: list[index])
        let base = UnsafeRawPointer(storage.baseAddress!)
        readLanes(layout, base, spare, output)
        // The individual fields now own this copy.
    }
}

@_silgen_name("ftls1_record_append")
public func appendRecord<T>(_ list: consuming [T], _ shape: Int, _ spare: Int,
                            _ input: UnsafePointer<UInt>) -> [T] {
    let layout = RecordShape(bits: shape)
    precondition(MemoryLayout<T>.size == layout.size)
    withUnsafeTemporaryAllocation(byteCount: layout.size, alignment: MemoryLayout<T>.alignment) { bytes in
        writeLanes(layout, bytes.baseAddress!, spare, input)
        // Input lanes are borrowed. Array.append takes a separate copy.
        list.append(bytes.baseAddress!.assumingMemoryBound(to: T.self).pointee)
    }
    return list
}

// Method thunks borrow the receiver. An indirect result transfers its
// owned lanes to Swift without retaining a second copy.
@_cdecl("ftls1_record_borrow")
public func borrowRecord(_ source: UnsafeRawPointer, _ shape: Int, _ output: UnsafeMutablePointer<UInt>) {
    readLanes(RecordShape(bits: shape), source, 0, output)
}

@_cdecl("ftls1_record_finish")
public func finishRecord(_ result: UnsafeMutableRawPointer, _ shape: Int, _ input: UnsafePointer<UInt>) {
    writeLanes(RecordShape(bits: shape), result, 0, input)
}

// Swift record returns only initialize the low byte of a discriminator
// slot. Its remaining bytes may still hold an earlier call's arguments.
private func discriminator(_ input: UnsafePointer<UInt>, _ lane: Int) -> UInt {
    UInt(UnsafeRawPointer(input + lane).load(as: UInt8.self))
}

@_cdecl("ftls1_record_finishOptional")
public func finishOptionalRecord(_ result: UnsafeMutableRawPointer, _ shape: Int, _ input: UnsafePointer<UInt>) {
    if discriminator(input, 0) != 0 { return finishRecord(result, shape, input + 1) }
    // Table layouts can supply their first spare reference after scalar
    // fields. Compact return layouts here have a leading String.
    if shape < 0 { RecordShape(bits: shape).setPresence(result, false) }
    else { result.storeBytes(of: 0 as UInt, toByteOffset: 8, as: UInt.self) }
}

@_cdecl("ftls1_record_readChild")
public func readChild(_ field: UnsafeRawPointer, _ shape: Int, _ output: UnsafeMutablePointer<UInt>) {
    let child = RecordShape(bits: shape)
    if child.present(field) {
        output[0] = 1
        readLanes(child, field, 0, output + 1)
    } else {
        output.initialize(repeating: 0, count: child.lanes + 1)
    }
}

@_cdecl("ftls1_record_writeChild")
public func writeChild(_ field: UnsafeMutableRawPointer, _ shape: Int, _ input: UnsafePointer<UInt>) {
    let child = RecordShape(bits: shape)
    let present = discriminator(input, 0) != 0
    child.setPresence(field, present)
    if present { writeLanes(child, field, 0, input + 1) }
}

private func readLanes(_ layout: RecordShape, _ base: UnsafeRawPointer, _ spare: Int,
                       _ output: UnsafeMutablePointer<UInt>) {
    var lane = 0
    for i in 0..<layout.count {
        let field = base + layout.offset(i)
        if layout.code(i) == 17 {
            readPacked(field, output + lane)
            lane += 10
        } else if let child = layout.child(i) {
            if layout.code(i) == 15 { readLanes(child, field, 0, output + lane) }
            else { readChild(field, child.bits, output + lane); lane += 1 }
            lane += child.lanes
        } else if layout.inlineWords(i) > 0 {
            let n = layout.inlineWords(i)
            let present = field.load(fromByteOffset: 8 * n, as: UInt8.self) == 0
            output[lane] = present ? 1 : 0
            for j in 0..<n { output[lane + j + 1] = present ? field.load(fromByteOffset: 8 * j, as: UInt.self) : 0 }
            lane += n + 1
        } else if layout.optional(i) {
            let present = field.load(fromByteOffset: 8, as: UInt8.self) == 0
            output[lane] = present ? 1 : 0
            output[lane + 1] = present ? field.load(as: UInt.self) : 0
            lane += 2
        } else if layout.byte(i) {
            let tag = UInt(field.load(as: UInt8.self))
            if let nilTag = layout.nilTag(i, spare: spare) {
                output[lane] = tag == nilTag ? 0 : 1
                lane += 1
            }
            output[lane] = tag
            lane += 1
        } else {
            if layout.nullableString(i) || layout.optionalList(i) {
                output[lane] = field.load(fromByteOffset: layout.optionalList(i) ? 0 : 8, as: UInt.self) == 0 ? 0 : 1
                lane += 1
            }
            output[lane] = field.load(as: UInt.self)
            lane += 1
            if layout.string(i) {
                output[lane] = field.load(fromByteOffset: 8, as: UInt.self)
                lane += 1
            }
        }
    }
}

private func writeLanes(_ layout: RecordShape, _ base: UnsafeMutableRawPointer, _ spare: Int,
                        _ input: UnsafePointer<UInt>) {
    var lane = 0
    for i in 0..<layout.count {
        let field = base + layout.offset(i)
        if layout.code(i) == 17 {
            writePacked(field, input + lane)
            lane += 10
        } else if let child = layout.child(i) {
            if layout.code(i) == 15 { writeLanes(child, field, 0, input + lane) }
            else { writeChild(field, child.bits, input + lane); lane += 1 }
            lane += child.lanes
        } else if layout.inlineWords(i) > 0 {
            let n = layout.inlineWords(i)
            for j in 0..<n { field.storeBytes(of: input[lane + j + 1], toByteOffset: 8 * j, as: UInt.self) }
            field.storeBytes(of: discriminator(input, lane) == 0 ? UInt8(1) : 0, toByteOffset: 8 * n, as: UInt8.self)
            lane += n + 1
        } else if layout.optional(i) {
            field.storeBytes(of: input[lane + 1], as: UInt.self)
            field.storeBytes(of: discriminator(input, lane) == 0 ? UInt8(1) : 0, toByteOffset: 8, as: UInt8.self)
            lane += 2
        } else if layout.byte(i) {
            var tag = discriminator(input, lane)
            if let nilTag = layout.nilTag(i, spare: spare) {
                tag = tag == 0 ? nilTag : discriminator(input, lane + 1)
                lane += 1
            }
            field.storeBytes(of: UInt8(truncatingIfNeeded: tag), as: UInt8.self)
            lane += 1
        } else {
            let nullable = layout.nullableString(i) || layout.optionalList(i)
            let absent = nullable && discriminator(input, lane) == 0
            if nullable { lane += 1 }
            field.storeBytes(of: absent ? 0 : input[lane], as: UInt.self)
            lane += 1
            if layout.string(i) {
                field.storeBytes(of: absent ? 0 : input[lane], toByteOffset: 8, as: UInt.self)
                lane += 1
            }
        }
    }
}

@_silgen_name("ftls1_record_decodeString")
public func decodeStringRecord(_ decoder: consuming any Decoder, _ destination: UnsafeMutablePointer<String>) throws {
    destination.initialize(to: try decoder.singleValueContainer().decode(String.self))
}

@_silgen_name("ftls1_record_encodeString")
public func encodeStringRecord(_ encoder: any Encoder, _ source: UnsafePointer<String>) throws {
    var container = encoder.singleValueContainer()
    try container.encode(source.pointee)
}
