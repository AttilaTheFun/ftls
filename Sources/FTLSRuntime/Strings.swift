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
