// The ARM64 ELF multi-payload layout stores a Swift value at byte zero
// and a discriminant at byte 16. Only read the active payload. In
// particular neither padding nor an empty case owns a reference.
private func kind(_ value: UnsafeRawPointer, _ shape: UInt) -> UInt {
    let tag = value.load(fromByteOffset: 16, as: UInt8.self)
    return (shape >> (UInt(tag) * 4)) & 15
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
