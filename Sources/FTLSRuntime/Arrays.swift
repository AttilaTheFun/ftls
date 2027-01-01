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

@_silgen_name("ftls1_bytes_distinctCount")
public func bytesDistinctCount(_ input: [UInt8]) -> Int { Set(input).count }

@_silgen_name("ftls1_bytes_get")
public func bytesGet(_ input: [UInt8], _ index: Int) -> UInt8 { input[index] }

@_silgen_name("ftls1_bytes_set")
public func bytesSet(_ input: consuming [UInt8], _ index: Int, _ value: UInt8) -> [UInt8] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_bytes_xor")
public func bytesXor(_ input: consuming [UInt8], _ index: Int, _ value: UInt8) -> [UInt8] {
    input[index] ^= value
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

@_silgen_name("ftls1_bytes_concat")
public func bytesConcat(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] { a + b }

@_silgen_name("ftls1_bytes_dropFirst")
public func bytesDropFirst(_ a: [UInt8], _ n: Int) -> [UInt8] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_bytes_insert")
public func bytesInsert(_ input: consuming [UInt8], _ value: UInt8, _ index: Int) -> [UInt8] {
    input.insert(value, at: index)
    return input
}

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

@_silgen_name("ftls1_ints_distinctCount")
public func intsDistinctCount(_ input: [Int]) -> Int { Set(input).count }

@_silgen_name("ftls1_ints_get")
public func intsGet(_ input: [Int], _ index: Int) -> Int { input[index] }

@_silgen_name("ftls1_ints_set")
public func intsSet(_ input: consuming [Int], _ index: Int, _ value: Int) -> [Int] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_ints_xor")
public func intsXor(_ input: consuming [Int], _ index: Int, _ value: Int) -> [Int] {
    input[index] ^= value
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

@_silgen_name("ftls1_ints_concat")
public func intsConcat(_ a: [Int], _ b: [Int]) -> [Int] { a + b }

@_silgen_name("ftls1_ints_dropFirst")
public func intsDropFirst(_ a: [Int], _ n: Int) -> [Int] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_ints_insert")
public func intsInsert(_ input: consuming [Int], _ value: Int, _ index: Int) -> [Int] {
    input.insert(value, at: index)
    return input
}

@_silgen_name("ftls1_bools_copy")
public func boolsCopy(_ input: [Bool]) -> [Bool] { input }

@_silgen_name("ftls1_bools_release")
public func boolsRelease(_ input: consuming [Bool]) {}

@_silgen_name("ftls1_bools_make")
public func boolsMake(_ value: Bool, _ count: Int) -> [Bool] {
    [Bool](repeating: value, count: count)
}

@_silgen_name("ftls1_bools_count")
public func boolsCount(_ input: [Bool]) -> Int { input.count }

@_silgen_name("ftls1_bools_distinctCount")
public func boolsDistinctCount(_ input: [Bool]) -> Int { Set(input).count }

@_silgen_name("ftls1_bools_get")
public func boolsGet(_ input: [Bool], _ index: Int) -> Bool { input[index] }

@_silgen_name("ftls1_bools_set")
public func boolsSet(_ input: consuming [Bool], _ index: Int, _ value: Bool) -> [Bool] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_bools_append")
public func boolsAppend(_ input: consuming [Bool], _ value: Bool) -> [Bool] {
    input.append(value)
    return input
}

@_silgen_name("ftls1_bools_removeFirst")
public func boolsRemoveFirst(_ input: consuming [Bool]) -> ([Bool], Bool) {
    let first = input.removeFirst()
    return (input, first)
}

@_silgen_name("ftls1_bools_equal")
public func boolsEqual(_ lhs: [Bool], _ rhs: [Bool]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_bools_concat")
public func boolsConcat(_ a: [Bool], _ b: [Bool]) -> [Bool] { a + b }

@_silgen_name("ftls1_bools_dropFirst")
public func boolsDropFirst(_ a: [Bool], _ n: Int) -> [Bool] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_bools_insert")
public func boolsInsert(_ input: consuming [Bool], _ value: Bool, _ index: Int) -> [Bool] {
    input.insert(value, at: index)
    return input
}

// String arguments are borrowed. Reads and removals return an owned String.
@_silgen_name("ftls1_strings_copy")
public func stringsCopy(_ input: [String]) -> [String] { input }

@_silgen_name("ftls1_strings_release")
public func stringsRelease(_ input: consuming [String]) {}

@_silgen_name("ftls1_strings_make")
public func stringsMake(_ value: String, _ count: Int) -> [String] {
    [String](repeating: value, count: count)
}

// The default argument generator passes a bounded sequence of zero-terminated
// literals. Return an owned array, including an element for every empty literal.
@_silgen_name("ftls1_strings_literal")
public func stringsLiteral(_ source: UnsafeRawPointer, _ count: Int) -> [String] {
    let bytes = UnsafeRawBufferPointer(start: source, count: count)
    var result: [String] = []
    var start = 0
    for end in bytes.indices where bytes[end] == 0 {
        result.append(String(decoding: bytes[start..<end], as: UTF8.self))
        start = end + 1
    }
    precondition(start == count)
    return result
}

@_silgen_name("ftls1_strings_count")
public func stringsCount(_ input: [String]) -> Int { input.count }

@_silgen_name("ftls1_strings_distinctCount")
public func stringsDistinctCount(_ input: [String]) -> Int { Set(input).count }

@_silgen_name("ftls1_strings_get")
public func stringsGet(_ input: [String], _ index: Int) -> String { input[index] }

@_silgen_name("ftls1_strings_set")
public func stringsSet(_ input: consuming [String], _ index: Int, _ value: String) -> [String] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_strings_append")
public func stringsAppend(_ input: consuming [String], _ value: String) -> [String] {
    input.append(value)
    return input
}

@_silgen_name("ftls1_strings_removeFirst")
public func stringsRemoveFirst(_ input: consuming [String]) -> ([String], String) {
    let first = input.removeFirst()
    return (input, first)
}

@_silgen_name("ftls1_strings_equal")
public func stringsEqual(_ lhs: [String], _ rhs: [String]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_strings_concat")
public func stringsConcat(_ a: [String], _ b: [String]) -> [String] { a + b }

@_silgen_name("ftls1_strings_dropFirst")
public func stringsDropFirst(_ a: [String], _ n: Int) -> [String] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_strings_insert")
public func stringsInsert(_ input: consuming [String], _ value: String, _ index: Int) -> [String] {
    input.insert(value, at: index)
    return input
}

// Called with the concrete byte enum's metatype and generic metadata.
// Allocate real Array<Element> storage so generic casts and COW retain
// the right runtime element type.
/// Requires a payload-free enum with exactly `count` consecutive tags.
@_silgen_name("ftls1_enum_cases")
public func unsafeEnumCases<Element>(_ count: Int, _ type: Element.Type) -> [Element] {
    precondition(MemoryLayout<Element>.size == 1 && (2...256).contains(count))
    return Array(unsafeUninitializedCapacity: count) { buffer, initialized in
        for index in 0..<count {
            (buffer.baseAddress! + index).initialize(to: unsafeBitCast(UInt8(index), to: Element.self))
        }
        initialized = count
    }
}

@_silgen_name("ftls1_scalars_copy")
public func scalarsCopy(_ input: [Unicode.Scalar]) -> [Unicode.Scalar] { input }

@_silgen_name("ftls1_scalars_release")
public func scalarsRelease(_ input: consuming [Unicode.Scalar]) {}

@_silgen_name("ftls1_scalars_make")
public func scalarsMake(_ value: Unicode.Scalar, _ count: Int) -> [Unicode.Scalar] {
    [Unicode.Scalar](repeating: value, count: count)
}

@_silgen_name("ftls1_scalars_count")
public func scalarsCount(_ input: [Unicode.Scalar]) -> Int { input.count }

@_silgen_name("ftls1_scalars_distinctCount")
public func scalarsDistinctCount(_ input: [Unicode.Scalar]) -> Int { Set(input).count }

@_silgen_name("ftls1_scalars_get")
public func scalarsGet(_ input: [Unicode.Scalar], _ index: Int) -> Unicode.Scalar { input[index] }

@_silgen_name("ftls1_scalars_set")
public func scalarsSet(_ input: consuming [Unicode.Scalar], _ index: Int, _ value: Unicode.Scalar) -> [Unicode.Scalar] {
    input[index] = value
    return input
}

@_silgen_name("ftls1_scalars_append")
public func scalarsAppend(_ input: consuming [Unicode.Scalar], _ value: Unicode.Scalar) -> [Unicode.Scalar] {
    input.append(value)
    return input
}

@_silgen_name("ftls1_scalars_removeFirst")
public func scalarsRemoveFirst(_ input: consuming [Unicode.Scalar]) -> ([Unicode.Scalar], Unicode.Scalar) {
    let first = input.removeFirst()
    return (input, first)
}

@_silgen_name("ftls1_scalars_equal")
public func scalarsEqual(_ lhs: [Unicode.Scalar], _ rhs: [Unicode.Scalar]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_scalars_concat")
public func scalarsConcat(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> [Unicode.Scalar] { a + b }

@_silgen_name("ftls1_scalars_dropFirst")
public func scalarsDropFirst(_ a: [Unicode.Scalar], _ n: Int) -> [Unicode.Scalar] { Array(a.dropFirst(n)) }

@_silgen_name("ftls1_scalars_insert")
public func scalarsInsert(_ input: consuming [Unicode.Scalar], _ value: Unicode.Scalar, _ index: Int) -> [Unicode.Scalar] {
    input.insert(value, at: index)
    return input
}
