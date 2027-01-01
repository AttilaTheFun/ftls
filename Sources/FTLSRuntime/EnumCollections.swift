/// A symbolic reference to a local protocol descriptor followed by "_p"
/// names its existential type. Open that exact type so its witnesses copy,
/// move and destroy every inline or boxed payload, including a nil optional.
private func existentialType(_ reference: UnsafePointer<UInt8>) -> Any.Type {
    guard let type = _getTypeByMangledNameInContext(reference, 7, genericContext: nil, genericArguments: nil) else {
        preconditionFailure("invalid protocol descriptor")
    }
    return type
}

@_silgen_name("ftls1_copyOptionalExistential")
public func copyOptionalExistential(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer,
                                    _ reference: UnsafePointer<UInt8>, _ required: Bool) {
    func copy<T>(_ type: T.Type) {
        let target = destination.assumingMemoryBound(to: Optional<T>.self)
        if required { target.initialize(to: .some(source.assumingMemoryBound(to: T.self).pointee)) }
        else { target.initialize(to: source.assumingMemoryBound(to: Optional<T>.self).pointee) }
    }
    _openExistential(existentialType(reference), do: copy)
}

@_silgen_name("ftls1_takeOptionalExistential")
public func takeOptionalExistential(_ destination: UnsafeMutableRawPointer, _ source: UnsafeMutableRawPointer,
                                    _ reference: UnsafePointer<UInt8>) {
    func take<T>(_ type: T.Type) {
        let target = destination.assumingMemoryBound(to: Optional<T>.self)
        target.pointee = source.assumingMemoryBound(to: Optional<T>.self).move()
    }
    _openExistential(existentialType(reference), do: take)
}

// These entry points receive the concrete enum metadata as Swift's
// implicit final generic argument. Arrays and dictionaries always store
// the actual element, including when a Swift client mutates them.
@_silgen_name("ftls1_payload_makeList")
public func newPayloadList<T>() -> [T] { [] }

@_silgen_name("ftls1_payload_makeMap")
public func newPayloadMap<T>() -> [String: T] { [:] }

@_silgen_name("ftls1_payload_copyList")
public func copyPayloadList<T>(_ list: [T]) -> [T] { list }

@_silgen_name("ftls1_payload_copyMap")
public func copyPayloadMap<T>(_ map: [String: T]) -> [String: T] { map }

@_silgen_name("ftls1_payload_dropList")
public func dropPayloadList<T>(_ list: consuming [T]) {}

@_silgen_name("ftls1_payload_dropMap")
public func dropPayloadMap<T>(_ map: consuming [String: T]) {}

@_silgen_name("ftls1_payload_countList")
public func countPayloadList<T>(_ list: [T]) -> Int { list.count }

@_silgen_name("ftls1_payload_countMap")
public func countPayloadMap<T>(_ map: [String: T]) -> Int { map.count }

@_silgen_name("ftls1_payload_keys")
public func payloadKeys<T>(_ map: [String: T]) -> [String] { Array(map.keys) }

@_silgen_name("ftls1_payload_equalMap")
public func equalPayloadMap<T>(_ a: [String: T], _ b: [String: T]) -> Bool {
    func equal<E: Equatable>(_ type: E.Type) -> Bool {
        unsafeBitCast(a, to: [String: E].self) == unsafeBitCast(b, to: [String: E].self)
    }
    let type = T.self as! any Equatable.Type
    return _openExistential(type, do: equal)
}

@_silgen_name("ftls1_payload_equalList")
public func equalPayloadList<T>(_ a: [T], _ b: [T]) -> Bool {
    func equal<E: Equatable>(_ type: E.Type) -> Bool {
        unsafeBitCast(a, to: [E].self) == unsafeBitCast(b, to: [E].self)
    }
    let type = T.self as! any Equatable.Type
    return _openExistential(type, do: equal)
}

// Project a borrowed register triple as T. The subscript or append
// operation takes an independent copy for collection storage.
private func element<T>(_ a: UInt, _ b: UInt, _ tag: UInt) -> T {
    precondition(MemoryLayout<T>.size == 17 && MemoryLayout<T>.alignment == 8)
    return withUnsafePointer(to: (a, b, tag)) {
        UnsafeRawPointer($0).assumingMemoryBound(to: T.self).pointee
    }
}

@_silgen_name("ftls1_payload_append")
public func appendPayload<T>(_ list: consuming [T], _ a: UInt, _ b: UInt, _ tag: UInt) -> [T] {
    list.append(element(a, b, tag))
    return list
}

@_silgen_name("ftls1_payload_insert")
public func insertPayload<T>(_ map: consuming [String: T], _ key: String, _ a: UInt, _ b: UInt,
                             _ tag: UInt, _ unique: Bool) -> [String: T] {
    let previous = map.updateValue(element(a, b, tag), forKey: key)
    precondition(!unique || previous == nil, "Duplicate dictionary literal key")
    return map
}

// Transfer an initialized copy to the caller without retaining a box.
// Zero padding first so reading a short payload never exposes stack data.
private func unpack<T>(_ value: T) -> (UInt, UInt, UInt) {
    precondition(MemoryLayout<T>.size == 17 && MemoryLayout<T>.alignment == 8)
    var words: (UInt, UInt, UInt) = (0, 0, 0)
    _ = withUnsafeMutablePointer(to: &words) {
        UnsafeMutableRawPointer($0).initializeMemory(as: T.self, to: value)
    }
    return words
}

@_silgen_name("ftls1_payload_at")
public func payloadAt<T>(_ list: [T], _ i: Int) -> (UInt, UInt, UInt) {
    unpack(list[i])
}

@_silgen_name("ftls1_payload_find")
public func findPayload<T>(_ map: [String: T], _ key: String) -> (UInt, UInt, UInt) {
    guard let item = map[key] else { return (0, 0, 255) }
    return unpack(item)
}

@_silgen_name("ftls1_payload_bits")
public func payloadBits(_ value: Double) -> UInt { UInt(value.bitPattern) }

@_silgen_name("ftls1_payload_double")
public func payloadDouble(_ bits: UInt) -> Double { Double(bitPattern: UInt64(bits)) }

@_silgen_name("ftls1_enum_at")
public func enumElement<T>(_ list: [T], _ i: Int) -> UInt32 {
    UInt32(unsafeBitCast(list[i], to: UInt8.self))
}

@_silgen_name("ftls1_enum_append")
public func appendEnum<T>(_ list: consuming [T], _ tag: UInt32) -> [T] {
    list.append(unsafeBitCast(UInt8(tag), to: T.self))
    return list
}

@_silgen_name("ftls1_enum_input")
public func enumInput(_ decoder: consuming any Decoder) throws -> String {
    try decoder.singleValueContainer().decode(String.self)
}


@_silgen_name("ftls1_stringMetadata")
public func stringMetadata() -> Any.Type { String.self }

@_silgen_name("ftls1_dictionaryGet")
public func dictionaryGet(_ map: [String: String], _ key: String) -> (Bool, String) {
    guard let value = map[key] else { return (false, "") }
    return (true, value)
}

@_silgen_name("ftls1_dictionaryPut")
public func dictionaryPut(_ map: consuming [String: String], _ key: String, _ value: String, _ unique: Bool) -> [String: String] {
    let previous = map.updateValue(value, forKey: key)
    precondition(!unique || previous == nil, "duplicate key in dictionary literal")
    return map
}

@_silgen_name("ftls1_arrayMetadata")
public func arrayMetadata(_ element: Any.Type) -> Any.Type {
    func array<T>(_ type: T.Type) -> Any.Type { [T].self }
    return _openExistential(element, do: array)
}

@_silgen_name("ftls1_arrayMapGet")
public func arrayMapGet<T>(_ map: [String: [T]], _ key: String) -> [T]? { map[key] }

@_silgen_name("ftls1_arrayMapPut")
public func arrayMapPut<T>(_ map: consuming [String: [T]], _ key: String, _ value: [T],
                           _ unique: Bool) -> [String: [T]] {
    let previous = map.updateValue(value, forKey: key)
    precondition(!unique || previous == nil, "duplicate key in dictionary literal")
    return map
}
