// Compiled with the host Swift toolchain. Default Swift arguments are
// borrowed and results are owned. Let the standard library handle native
// storage, immortal literals, bridged values and Unicode equivalence.
@_silgen_name("ftls1_string_copy")
public func ownedString(_ value: String) -> String { value }

@_silgen_name("ftls1_string_equal")
public func stringsEqual(_ a: String, _ b: String) -> Bool { a == b }

@_silgen_name("ftls1_string_less")
public func stringPrecedes(_ a: String, _ b: String) -> Bool { a < b }

@_silgen_name("ftls1_string_hasPrefix")
public func prefixMatches(_ text: String, _ prefix: String) -> Bool { text.hasPrefix(prefix) }

@_silgen_name("ftls1_string_hasSuffix")
public func suffixMatches(_ text: String, _ suffix: String) -> Bool { text.hasSuffix(suffix) }

@_silgen_name("ftls1_string_contains")
public func containsText(_ text: String, _ part: String) -> Bool { text.contains(part) }

@_silgen_name("ftls1_string_count")
public func characterCount(_ text: String) -> Int { text.count }

@_silgen_name("ftls1_string_isEmpty")
public func emptyString(_ text: String) -> Bool { text.isEmpty }

@_silgen_name("ftls1_string_release")
public func releaseString(_ value: consuming String) {}

@_silgen_name("ftls1_string_concat")
public func concatenate(_ a: String, _ b: String) -> String { a + b }

@_silgen_name("ftls1_string_append")
public func appendString(_ value: consuming String, _ suffix: String) -> String {
    value += suffix
    return value
}

@_silgen_name("ftls1_string_removeLast")
public func removingLast(_ value: consuming String) -> String {
    value.removeLast()
    return value
}

@_silgen_name("ftls1_string_uppercase")
public func uppercase(_ value: String) -> String { value.uppercased() }

@_silgen_name("ftls1_string_lowercase")
public func lowercase(_ value: String) -> String { value.lowercased() }

@_silgen_name("ftls1_string_utf8")
public func utf8Bytes(_ value: String) -> [UInt8] { Array(value.utf8) }

@_silgen_name("ftls1_string_decode")
public func decodeUTF8(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }
