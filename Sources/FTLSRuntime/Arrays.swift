// Keep Swift.Array opaque to FTLS. The scalar path borrows a single word.
// The mutating path transfers the caller's +1 into a consuming parameter
// and returns its replacement at +1. Swift owns the uniqueness check,
// bounds traps, element storage and deallocation.

@_silgen_name("ftls1_bytes_copy")
public func bytesCopy(_ input: [UInt8]) -> [UInt8] { input }

@_silgen_name("ftls1_bytes_release")
public func bytesRelease(_ input: consuming [UInt8]) {}

@_silgen_name("ftls1_bytes_make")
public func bytesMake(_ value: UInt8, _ count: Int) -> [UInt8] {
    [UInt8](repeating: value, count: count)
}

@_silgen_name("ftls1_bytes_count")
public func bytesCount(_ input: [UInt8]) -> Int { input.count }

@_silgen_name("ftls1_bytes_get")
public func bytesGet(_ input: [UInt8], _ index: Int) -> UInt8 { input[index] }

@_silgen_name("ftls1_bytes_set")
public func bytesSet(_ input: consuming [UInt8], _ index: Int, _ value: UInt8) -> [UInt8] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_bytes_append")
public func bytesAppend(_ input: consuming [UInt8], _ value: UInt8) -> [UInt8] {
    input.append(value)
    return input
}

@_silgen_name("ftls1_bytes_removeFirst")
public func bytesRemoveFirst(_ input: consuming [UInt8]) -> ([UInt8], UInt8) {
    let first = input.removeFirst()
    return (input, first)
}

@_silgen_name("ftls1_bytes_equal")
public func bytesEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_ints_copy")
public func intsCopy(_ input: [Int]) -> [Int] { input }

@_silgen_name("ftls1_ints_release")
public func intsRelease(_ input: consuming [Int]) {}

@_silgen_name("ftls1_ints_make")
public func intsMake(_ value: Int, _ count: Int) -> [Int] {
    [Int](repeating: value, count: count)
}

@_silgen_name("ftls1_ints_count")
public func intsCount(_ input: [Int]) -> Int { input.count }

@_silgen_name("ftls1_ints_get")
public func intsGet(_ input: [Int], _ index: Int) -> Int { input[index] }

@_silgen_name("ftls1_ints_set")
public func intsSet(_ input: consuming [Int], _ index: Int, _ value: Int) -> [Int] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_ints_append")
public func intsAppend(_ input: consuming [Int], _ value: Int) -> [Int] {
    input.append(value)
    return input
}

@_silgen_name("ftls1_ints_removeFirst")
public func intsRemoveFirst(_ input: consuming [Int]) -> ([Int], Int) {
    let first = input.removeFirst()
    return (input, first)
}

@_silgen_name("ftls1_ints_equal")
public func intsEqual(_ lhs: [Int], _ rhs: [Int]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_bytes_concat")
public func bytesConcat(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { a + b }

@_silgen_name("ftls1_bytes_dropFirst")
public func bytesDropFirst(_ a: [UInt8], _ n: Int) -> [UInt8] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_bytes_insert")
public func bytesInsert(_ input: consuming [UInt8], _ value: UInt8, _ index: Int) -> [UInt8] {
    input.insert(value, at: index)
    return input
}

@_silgen_name("ftls1_ints_concat")
public func intsConcat(_ a: [Int], _ b: [Int]) -> [Int] { a + b }

@_silgen_name("ftls1_ints_dropFirst")
public func intsDropFirst(_ a: [Int], _ n: Int) -> [Int] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_ints_insert")
public func intsInsert(_ input: consuming [Int], _ value: Int, _ index: Int) -> [Int] {
    input.insert(value, at: index)
    return input
}
