// A single String payload on ARM64 Linux leaves the first 4096 values
// of its object word for empty cases and extra inhabitants. None of
// these own a String, even if a stale first word is still present.
private func containsStringPayload(_ value: UnsafeRawPointer) -> Bool {
    value.load(fromByteOffset: 8, as: UInt.self) >= 4096
}

@_silgen_name("ftls1_stringEnum_destroy")
public func destroyStringEnum(_ value: UnsafeMutableRawPointer, _ type: Any.Type) {
    if containsStringPayload(value) {
        value.assumingMemoryBound(to: String.self).deinitialize(count: 1)
    }
}

@_silgen_name("ftls1_stringEnum_copy")
public func copyStringEnum(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                           _ type: Any.Type) -> UnsafeMutableRawPointer {
    if containsStringPayload(source) {
        destination.initializeMemory(as: String.self, to: source.assumingMemoryBound(to: String.self).pointee)
    } else {
        destination.copyMemory(from: source, byteCount: MemoryLayout<String>.size)
    }
    return destination
}

@_silgen_name("ftls1_stringEnum_assign")
public func assignStringEnum(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                             _ type: Any.Type) -> UnsafeMutableRawPointer {
    if destination == source { return destination }
    destroyStringEnum(destination, type)
    return copyStringEnum(destination, source, type)
}

@_silgen_name("ftls1_stringEnum_takeAssign")
public func takeStringEnum(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                           _ type: Any.Type) -> UnsafeMutableRawPointer {
    if destination != source {
        destroyStringEnum(destination, type)
        destination.copyMemory(from: source, byteCount: MemoryLayout<String>.size)
    }
    return destination
}

// One payload, an ordinary record of two nonoptional Strings. Its first
// object word carries all tags. The other words are undefined in empty
// cases, including after destructive injection and optional projection.
@_silgen_name("ftls1_pairEnum_destroy")
public func destroyPairEnum(_ value: UnsafeMutableRawPointer, _ type: Any.Type) {
    if containsStringPayload(value) {
        value.assumingMemoryBound(to: String.self).deinitialize(count: 2)
    }
}

@_silgen_name("ftls1_pairEnum_copy")
public func copyPairEnum(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                         _ type: Any.Type) -> UnsafeMutableRawPointer {
    if containsStringPayload(source) {
        destination.assumingMemoryBound(to: String.self)
            .initialize(from: source.assumingMemoryBound(to: String.self), count: 2)
    } else {
        destination.copyMemory(from: source, byteCount: 2 * MemoryLayout<String>.stride)
    }
    return destination
}

@_silgen_name("ftls1_pairEnum_assign")
public func assignPairEnum(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                           _ type: Any.Type) -> UnsafeMutableRawPointer {
    if destination == source { return destination }
    destroyPairEnum(destination, type)
    return copyPairEnum(destination, source, type)
}

@_silgen_name("ftls1_pairEnum_takeAssign")
public func takePairEnum(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                         _ type: Any.Type) -> UnsafeMutableRawPointer {
    if destination != source {
        destroyPairEnum(destination, type)
        destination.copyMemory(from: source, byteCount: 2 * MemoryLayout<String>.stride)
    }
    return destination
}

@_silgen_name("ftls1_pairEnum_equal")
public func equalPairEnum(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer) -> Bool {
    let a = containsStringPayload(lhs), b = containsStringPayload(rhs)
    guard a && b else { return a == b }
    let l = lhs.assumingMemoryBound(to: String.self), r = rhs.assumingMemoryBound(to: String.self)
    return l[0] == r[0] && l[1] == r[1]
}

@_silgen_name("ftls1_pairEnum_hash")
public func hashPairEnum(_ hasher: inout Hasher, _ value: UnsafeRawPointer, _ index: Int) {
    guard containsStringPayload(value) else {
        hasher.combine(1 - index)
        return
    }
    hasher.combine(index)
    let strings = value.assumingMemoryBound(to: String.self)
    hasher.combine(strings[0])
    hasher.combine(strings[1])
}

@_silgen_name("ftls1_pairEnum_hashValue")
public func hashValuePairEnum(_ value: UnsafeRawPointer, _ index: Int) -> Int {
    var hasher = Hasher()
    hashPairEnum(&hasher, value, index)
    return hasher.finalize()
}

// At least one case stores two Strings. All cases have a tag at byte
// 32. For a one-String case, bytes 16..<32 never own a reference.
private func stringCaseTag(_ value: UnsafeRawPointer) -> Int {
    Int(value.load(fromByteOffset: 32, as: UInt8.self))
}

private func stringCaseCount(_ value: UnsafeRawPointer, _ pairs: Int) -> Int {
    1 + ((pairs >> stringCaseTag(value)) & 1)
}

@_silgen_name("ftls1_stringCases_destroy")
public func destroyStringCase(_ value: UnsafeMutableRawPointer, _ type: Any.Type, _ pairs: Int) {
    value.assumingMemoryBound(to: String.self).deinitialize(count: stringCaseCount(value, pairs))
}

@_silgen_name("ftls1_stringCases_copy")
public func copyStringCase(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                           _ type: Any.Type, _ pairs: Int) -> UnsafeMutableRawPointer {
    destination.assumingMemoryBound(to: String.self)
        .initialize(from: source.assumingMemoryBound(to: String.self), count: stringCaseCount(source, pairs))
    destination.storeBytes(of: UInt8(stringCaseTag(source)), toByteOffset: 32, as: UInt8.self)
    return destination
}

@_silgen_name("ftls1_stringCases_assign")
public func assignStringCase(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                             _ type: Any.Type, _ pairs: Int) -> UnsafeMutableRawPointer {
    if destination == source { return destination }
    destroyStringCase(destination, type, pairs)
    return copyStringCase(destination, source, type, pairs)
}

@_silgen_name("ftls1_stringCases_takeAssign")
public func takeStringCase(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                           _ type: Any.Type, _ pairs: Int) -> UnsafeMutableRawPointer {
    if destination != source {
        destroyStringCase(destination, type, pairs)
        destination.copyMemory(from: source, byteCount: 33)
    }
    return destination
}

@_silgen_name("ftls1_stringCases_equal")
public func equalStringCases(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ pairs: Int) -> Bool {
    guard stringCaseTag(lhs) == stringCaseTag(rhs) else { return false }
    let a = lhs.assumingMemoryBound(to: String.self), b = rhs.assumingMemoryBound(to: String.self)
    return a[0] == b[0] && (stringCaseCount(lhs, pairs) == 1 || a[1] == b[1])
}

@_silgen_name("ftls1_stringCases_hash")
public func hashStringCase(_ hasher: inout Hasher, _ value: UnsafeRawPointer, _ pairs: Int) {
    hasher.combine(stringCaseTag(value))
    let fields = value.assumingMemoryBound(to: String.self)
    hasher.combine(fields[0])
    if stringCaseCount(value, pairs) == 2 { hasher.combine(fields[1]) }
}

@_silgen_name("ftls1_stringCases_hashValue")
public func hashValueStringCase(_ value: UnsafeRawPointer, _ pairs: Int) -> Int {
    var hasher = Hasher()
    hashStringCase(&hasher, value, pairs)
    return hasher.finalize()
}

// The ARM64 ELF multi-payload layout stores a Swift value at byte zero
// and a discriminant at byte 16. Only read the active payload. In
// particular neither padding nor an empty case owns a reference.
private func kind(_ value: UnsafeRawPointer, _ shape: UInt) -> UInt {
    let tag = value.load(fromByteOffset: 16, as: UInt8.self)
    return (shape >> (UInt(tag & 15) * 4)) & 15
}

@_silgen_name("ftls1_payload_destroy")
public func destroyPayload(_ value: UnsafeMutableRawPointer, _ type: Any.Type, _ shape: UInt) {
    func drop<T>(_ payload: T.Type) {
        value.assumingMemoryBound(to: payload).deinitialize(count: 1)
    }
    func collection<T>(_ element: T.Type) {
        if kind(value, shape) == 5 { drop([T].self) }
        else { drop([String: T].self) }
    }
    switch kind(value, shape) {
    case 7: drop(String?.self)
    case 4: drop(String.self)
    case 5, 6: _openExistential(type, do: collection)
    default: break
    }
}

@_silgen_name("ftls1_payload_copy")
public func copyPayload(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                        _ type: Any.Type, _ shape: UInt) -> UnsafeMutableRawPointer {
    func copy<T>(_ payload: T.Type) {
        destination.initializeMemory(as: payload, to: source.assumingMemoryBound(to: payload).pointee)
    }
    func collection<T>(_ element: T.Type) {
        if kind(source, shape) == 5 { copy([T].self) }
        else { copy([String: T].self) }
    }
    switch kind(source, shape) {
    case 7: copy(String?.self)
    case 4: copy(String.self)
    case 5, 6: _openExistential(type, do: collection)
    default:
        destination.copyMemory(from: source, byteCount: 17)
        return destination
    }
    (destination + 16).copyMemory(from: source + 16, byteCount: 1)
    return destination
}

@_silgen_name("ftls1_payload_assign")
public func assignPayload(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                          _ type: Any.Type, _ shape: UInt) -> UnsafeMutableRawPointer {
    if destination == source { return destination }
    destroyPayload(destination, type, shape)
    return copyPayload(destination, source, type, shape)
}

@_silgen_name("ftls1_payload_takeAssign")
public func takePayload(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                        _ type: Any.Type, _ shape: UInt) -> UnsafeMutableRawPointer {
    if destination != source {
        destroyPayload(destination, type, shape)
        destination.copyMemory(from: source, byteCount: 17)
    }
    return destination
}

@_silgen_name("ftls1_payload_equal")
public func equalPayload(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ type: Any.Type, _ shape: UInt) -> Bool {
    guard a.load(fromByteOffset: 16, as: UInt8.self) == b.load(fromByteOffset: 16, as: UInt8.self) else {
        return false
    }
    func equal<T: Equatable>(_ payload: T.Type) -> Bool {
        a.assumingMemoryBound(to: payload).pointee == b.assumingMemoryBound(to: payload).pointee
    }
    func collection<T: Equatable>(_ element: T.Type) -> Bool {
        if kind(a, shape) == 5 { return equal([T].self) }
        return equal([String: T].self)
    }
    switch kind(a, shape) {
    case 1: return equal(Bool.self)
    case 2: return equal(Int.self)
    case 3: return equal(Double.self)
    case 7: return equal(String?.self)
    case 4: return equal(String.self)
    case 5, 6:
        let conforming = type as! any Equatable.Type
        return _openExistential(conforming, do: collection)
    default: return true
    }
}

// A two-payload enum with one Int and one six-case recursive value.
// The outer tag occupies the top two bits of the inner discriminator.
// A separate optional presence lane precedes the nine private lanes.
@_cdecl("ftls1_packed_read")
public func readPacked(_ value: UnsafeRawPointer, _ output: UnsafeMutablePointer<UInt>) {
    let present = value.load(fromByteOffset: 16, as: UInt8.self) != 248
    output[0] = present ? 1 : 0
    if present { readRequiredPacked(value, output + 1) }
    else { (output + 1).initialize(repeating: 0, count: 9) }
}

@_cdecl("ftls1_packed_readRequired")
public func readRequiredPacked(_ value: UnsafeRawPointer, _ output: UnsafeMutablePointer<UInt>) {
    let tag = value.load(fromByteOffset: 16, as: UInt8.self)
    output.initialize(repeating: 0, count: 9)
    switch tag >> 6 {
    case 0:
        output[1] = value.load(as: UInt.self)
    case 1:
        output[0] = 2
        let inner = tag & 7
        if inner == 5 { return }
        output[2] = UInt(inner) + 1
        switch inner {
        case 0: output[3] = UInt(value.load(as: UInt8.self) & 1)
        case 1: output[4] = value.load(as: UInt.self)
        case 2:
            output[5] = value.load(as: UInt.self)
            output[6] = value.load(fromByteOffset: 8, as: UInt.self)
        case 3, 4: output[4 + Int(inner)] = value.load(as: UInt.self)
        default: break
        }
    default: output[0] = 1
    }
}

func writePacked(_ value: UnsafeMutableRawPointer, _ input: UnsafePointer<UInt>) {
    var tag: UInt8 = 248
    var low: UInt = 0, high: UInt = 0
    if input[0] & 1 != 0 {
        switch input[1] & 255 {
        case 0: tag = 0; low = input[2]
        case 1: tag = 128
        default:
            let inner = Int(input[3] & 255)
            tag = 64 + UInt8(inner == 0 ? 5 : inner - 1)
            switch inner {
            case 1: low = input[4] & 1
            case 2: low = input[5]
            case 3: low = input[6]; high = input[7]
            case 4, 5: low = input[4 + inner]
            default: break
            }
        }
    }
    value.storeBytes(of: low, as: UInt.self)
    value.storeBytes(of: high, toByteOffset: 8, as: UInt.self)
    value.storeBytes(of: tag, toByteOffset: 16, as: UInt8.self)
}

@_cdecl("ftls1_packed_destroy")
public func destroyPacked(_ value: UnsafeMutableRawPointer) {
    switch value.load(fromByteOffset: 16, as: UInt8.self) {
    case 66: value.assumingMemoryBound(to: String.self).deinitialize(count: 1)
    case 67, 68: value.assumingMemoryBound(to: AnyObject.self).deinitialize(count: 1)
    default: break
    }
}

@_cdecl("ftls1_packed_copy")
public func copyPacked(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer) -> UnsafeMutableRawPointer {
    let tag = source.load(fromByteOffset: 16, as: UInt8.self)
    switch tag {
    case 66: destination.initializeMemory(as: String.self, to: source.assumingMemoryBound(to: String.self).pointee)
    case 67, 68: destination.initializeMemory(as: AnyObject.self, to: source.assumingMemoryBound(to: AnyObject.self).pointee)
    default: destination.copyMemory(from: source, byteCount: 16)
    }
    destination.storeBytes(of: tag, toByteOffset: 16, as: UInt8.self)
    return destination
}

@_cdecl("ftls1_packed_assign")
public func assignPacked(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer) -> UnsafeMutableRawPointer {
    if destination == source { return destination }
    destroyPacked(destination)
    return copyPacked(destination, source)
}

@_cdecl("ftls1_packed_takeAssign")
public func takePacked(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer) -> UnsafeMutableRawPointer {
    if destination != source {
        destroyPacked(destination)
        destination.copyMemory(from: source, byteCount: 17)
    }
    return destination
}

@_silgen_name("ftls1_packed_equal")
public func equalPacked(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, _ type: Any.Type) -> Bool {
    let tag = a.load(fromByteOffset: 16, as: UInt8.self)
    let other = b.load(fromByteOffset: 16, as: UInt8.self)
    if tag >> 6 == 0 { return other >> 6 == 0 && a.load(as: Int.self) == b.load(as: Int.self) }
    guard tag == other else { return false }
    if tag >> 6 != 1 { return true }
    // Mask off the two outer bits before indexing the inner case map.
    return equalPayload(a, b, type, 0x65431)
}

@_cdecl("ftls1_packed_getExtra")
public func packedExtra(_ value: UnsafeRawPointer) -> UInt32 {
    let bits = UInt32(value.load(fromByteOffset: 16, as: UInt8.self)) >> 3
    let rotated = ((bits >> 3) | (bits << 2)) & 31
    return rotated <= 2 ? 0 : 32 - rotated
}

@_cdecl("ftls1_packed_storeExtra")
public func storePackedExtra(_ value: UnsafeMutableRawPointer, _ extra: UInt32) {
    guard extra != 0 else { return }
    let bits = 32 - extra
    value.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
    value.storeBytes(of: UInt8(truncatingIfNeeded: ((bits >> 2) | (bits << 3)) << 3), toByteOffset: 16, as: UInt8.self)
}

@_cdecl("ftls1_packed_inject")
public func injectPacked(_ value: UnsafeMutableRawPointer, _ tag: UInt32) {
    if tag >= 2 {
        value.storeBytes(of: UInt(tag - 2), as: UInt.self)
        value.storeBytes(of: UInt(0), toByteOffset: 8, as: UInt.self)
        value.storeBytes(of: UInt8(128), toByteOffset: 16, as: UInt8.self)
    } else {
        let inner = value.load(fromByteOffset: 16, as: UInt8.self) & 7
        value.storeBytes(of: inner | UInt8(tag << 6), toByteOffset: 16, as: UInt8.self)
    }
}

@_silgen_name("ftls1_packed_get")
public func getPacked(_ value: UnsafeRawPointer) -> (UInt, UInt, UInt8) {
    withUnsafeTemporaryAllocation(byteCount: 24, alignment: 8) { buffer in
        let result = copyPacked(buffer.baseAddress!, value)
        return (result.load(as: UInt.self), result.load(fromByteOffset: 8, as: UInt.self),
                result.load(fromByteOffset: 16, as: UInt8.self))
    }
}

@_cdecl("ftls1_packed_set")
public func setPacked(_ low: UInt, _ high: UInt, _ tag: UInt8, _ value: UnsafeMutableRawPointer) {
    destroyPacked(value)
    value.storeBytes(of: low, as: UInt.self)
    value.storeBytes(of: high, toByteOffset: 8, as: UInt.self)
    value.storeBytes(of: tag, toByteOffset: 16, as: UInt8.self)
}
