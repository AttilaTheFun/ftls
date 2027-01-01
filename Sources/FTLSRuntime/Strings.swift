// Compiled with the host Swift toolchain. Default Swift arguments are
// borrowed and results are owned. Let the standard library handle native
// storage, immortal literals, bridged values and Unicode equivalence.
@_silgen_name("ftls1_string_copy")
public func ownedString(_ value: String) -> String { value }

@_silgen_name("ftls1_string_describeError")
public func describeError(_ error: any Error) -> String { "\(error)" }

@_silgen_name("ftls1_string_equal")
public func stringsEqual(_ a: String, _ b: String) -> Bool { a == b }

@_silgen_name("ftls1_string_less")
public func stringPrecedes(_ a: String, _ b: String) -> Bool { a < b }

@_silgen_name("ftls1_string_hasPrefix")
public func prefixMatches(_ text: String, _ prefix: String) -> Bool { text.hasPrefix(prefix) }

@_silgen_name("ftls1_string_hasSuffix")
public func suffixMatches(_ text: String, _ suffix: String) -> Bool { text.hasSuffix(suffix) }

@_silgen_name("ftls1_string_arrayContains")
public func containsString(_ values: [String], _ value: String) -> Bool { values.contains(value) }

@_silgen_name("ftls1_string_contains")
public func containsText(_ text: String, _ part: String) -> Bool { text.contains(part) }

@_silgen_name("ftls1_string_count")
public func characterCount(_ text: String) -> Int { text.count }

@_silgen_name("ftls1_string_utf8Count")
public func utf8Count(_ text: String) -> Int { text.utf8.count }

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

@_silgen_name("ftls1_string_signed")
public func signedString(_ n: Int64) -> String { String(n) }

@_silgen_name("ftls1_string_unsigned")
public func unsignedString(_ n: UInt64) -> String { String(n) }

@_silgen_name("ftls1_string_boolean")
public func booleanString(_ b: Bool) -> String { String(b) }

@_silgen_name("ftls1_string_splitCount")
public func componentCount(_ input: String, _ separator: String) -> Int {
    input.split(separator: Character(separator)).count
}

@_silgen_name("ftls1_string_splitContains")
public func containsComponent(_ input: String, _ separator: String, _ part: String) -> Bool {
    input.split(separator: Character(separator)).contains(Substring(part))
}

@_silgen_name("ftls1_string_dropFirst")
public func droppingPrefix(_ text: String, _ count: Int) -> String {
    String(text.dropFirst(count))
}

@_silgen_name("ftls1_string_splitFirst")
public func firstComponent(_ input: String, _ separator: String, _ omit: Bool, _ fallback: String) -> String {
    let pieces = input.split(separator: Character(separator), maxSplits: 1, omittingEmptySubsequences: omit)
    guard let first = pieces.first else { return fallback }
    return String(first)
}

@_silgen_name("ftls1_string_join")
public func stringJoin(_ values: [String], _ separator: String) -> String {
    values.joined(separator: separator)
}

// FTLS-local indices count UTF-8 bytes. Use the standard library for
// Character traversal, including extended grapheme clusters.
private func position(_ text: String, _ offset: Int) -> String.Index {
    text.utf8.index(text.startIndex, offsetBy: offset)
}

@_silgen_name("ftls1_string_firstIndex")
public func firstCharacterIndex(_ text: String, _ key: String) -> Int {
    guard let i = text.firstIndex(of: Character(key)) else { return -1 }
    return text.utf8.distance(from: text.startIndex, to: i)
}

@_silgen_name("ftls1_string_indexAfter")
public func nextCharacterIndex(_ text: String, _ offset: Int) -> Int {
    let next = text.index(after: position(text, offset))
    return text.utf8.distance(from: text.startIndex, to: next)
}

@_silgen_name("ftls1_string_before")
public func beforeIndex(_ text: String, _ offset: Int) -> String {
    String(text[..<position(text, offset)])
}

@_silgen_name("ftls1_string_through")
public func throughIndex(_ text: String, _ offset: Int) -> String {
    String(text[...position(text, offset)])
}

@_silgen_name("ftls1_string_from")
public func fromIndex(_ text: String, _ offset: Int) -> String {
    String(text[position(text, offset)...])
}

// An immutable offsets table followed by concatenated UTF-8. Both the
// count and the address come from the emitting module's enum declaration.
@_silgen_name("ftls1_enum_raw")
public func enumRawText(_ tag: UInt8, _ offsets: UnsafePointer<UInt32>) -> String {
    let i = Int(tag)
    let first = Int(offsets[i]), end = Int(offsets[i + 1])
    let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(offsets) + first, count: end - first)
    return String(decoding: bytes, as: UTF8.self)
}

@_silgen_name("ftls1_enum_lookup")
public func enumLookup(_ value: consuming String, _ offsets: UnsafePointer<UInt32>, _ count: Int) -> UInt16 {
    for i in 0..<count where enumRawText(UInt8(i), offsets) == value { return UInt16(i) }
    // Optional.none uses the first spare tag. With 256 cases the extra
    // discriminator is the byte immediately following the payload.
    return UInt16(count)
}

// Match the standard RawRepresentable defaults. Hashing the ordinal would
// disagree with clients calling the default implementations directly.
@_silgen_name("ftls1_enum_hashValue")
public func enumHashValue(_ tag: UInt8, _ offsets: UnsafePointer<UInt32>) -> Int {
    enumRawText(tag, offsets).hashValue
}

@_silgen_name("ftls1_enum_hashInto")
public func enumHashInto(_ hasher: inout Hasher, _ tag: UInt8, _ offsets: UnsafePointer<UInt32>) {
    enumRawText(tag, offsets).hash(into: &hasher)
}

@_silgen_name("ftls1_enum_rawHash")
public func enumRawHash(_ seed: Int, _ tag: UInt8, _ offsets: UnsafePointer<UInt32>) -> Int {
    enumRawText(tag, offsets)._rawHashValue(seed: seed)
}

// Encoder and Decoder are passed as opaque Swift existentials. Keep the
// throwing calls in Swift so the standard error register and ownership
// conventions also apply when a container throws before initialization.
@_silgen_name("ftls1_enum_decode")
public func enumDecode(_ decoder: consuming any Decoder, _ output: UnsafeMutableRawPointer,
                       _ offsets: UnsafePointer<UInt32>, _ count: Int) throws {
    let input = try decoder.singleValueContainer()
    let raw = try input.decode(String.self)
    let tag = enumLookup(raw, offsets, count)
    guard tag < count else {
        throw DecodingError.dataCorruptedError(in: input, debugDescription: "Invalid enum raw value: \(raw)")
    }
    output.storeBytes(of: UInt8(tag), as: UInt8.self)
}

@_silgen_name("ftls1_enum_encode")
public func enumEncode(_ encoder: any Encoder, _ tag: UInt8, _ offsets: UnsafePointer<UInt32>) throws {
    var output = encoder.singleValueContainer()
    try output.encode(enumRawText(tag, offsets))
}

@_silgen_name("ftls1_string_unicodeScalars")
public func unicodeElements(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

@_silgen_name("ftls1_string_appendScalar")
public func appendScalar(_ text: consuming String, _ scalar: Unicode.Scalar) -> String {
    text.unicodeScalars.append(scalar)
    return text
}

@_silgen_name("ftls1_string_repeating")
public func repeatedText(_ text: String, _ count: Int) -> String {
    String(repeating: text, count: count)
}

@_silgen_name("ftls1_string_signedRadix")
public func signedText(_ number: Int64, _ radix: Int, _ uppercase: Bool) -> String {
    String(number, radix: radix, uppercase: uppercase)
}

@_silgen_name("ftls1_string_unsignedRadix")
public func unsignedText(_ number: UInt64, _ radix: Int, _ uppercase: Bool) -> String {
    String(number, radix: radix, uppercase: uppercase)
}

@_silgen_name("ftls1_string_appendScalars")
public func appendScalars(_ text: consuming String, _ scalars: [Unicode.Scalar],
                          _ start: Int, _ end: Int) -> String {
    text.unicodeScalars.append(contentsOf: scalars[start..<end])
    return text
}

@_silgen_name("ftls1_string_doubleText")
public func doubleText(_ value: Double) -> String { String(value) }

// Preserve every floating-point value, including signed zero and NaN.
// The native emitter transfers the second integer lane to a Double register.
@_silgen_name("ftls1_string_parseDouble")
public func parseDouble(_ text: String) -> (Bool, UInt64) {
    guard let value = Double(text) else { return (false, 0) }
    return (true, value.bitPattern)
}

@_silgen_name("ftls1_string_roundDouble")
public func roundDouble(_ value: Double) -> Double { value.rounded() }

@_silgen_name("ftls1_string_truncateDouble")
public func truncateDouble(_ value: Double) -> Double { value.rounded(.towardZero) }

@_silgen_name("ftls1_string_integerDouble")
public func integerDouble(_ value: Double) -> Int64 { Int64(value) }

@_silgen_name("ftls1_string_splitHead")
public func splitHead(_ text: String, _ separator: String) -> String? {
    text.split(separator: Character(separator), maxSplits: 1).first.map(String.init)
}

@_silgen_name("ftls1_string_splitStrings")
public func splitStrings(_ text: String, _ separator: String) -> [String] {
    text.split(separator: Character(separator)).map(String.init)
}

@_silgen_name("ftls1_string_allNumbers")
public func allNumbers(_ text: String) -> Bool {
    text.allSatisfy(\.isNumber)
}

@_silgen_name("ftls1_string_uppercasePrefix")
public func uppercasePrefix(_ text: String, _ count: Int) -> String {
    text.prefix(count).uppercased()
}

@_silgen_name("ftls1_string_firstCharacter")
public func firstGrapheme(_ text: String) -> String? { text.first.map(String.init) }

@_silgen_name("ftls1_string_lastCharacter")
public func lastGrapheme(_ text: String) -> String? { text.last.map(String.init) }

@_silgen_name("ftls1_string_whitespace")
public func characterWhitespace(_ text: String) -> Bool { Character(text).isWhitespace }

@_silgen_name("ftls1_string_newline")
public func characterNewline(_ text: String) -> Bool { Character(text).isNewline }

@_silgen_name("ftls1_string_dropLast")
public func droppingSuffix(_ text: String) -> String { String(text.dropLast()) }

@_silgen_name("ftls1_string_removeFirstSlice")
public func removeFirstSlice(_ value: consuming String) -> (String, Int) {
    let start = value.utf8.count
    value.removeFirst()
    return (value, start - value.utf8.count)
}

@_silgen_name("ftls1_string_sliceTail")
public func sliceTail(_ text: String) -> (String, Int) {
    guard !text.isEmpty else { return ("", 0) }
    let start = text.index(after: text.startIndex)
    return (String(text[start...]), text.utf8.distance(from: text.startIndex, to: start))
}

@_silgen_name("ftls1_tag_hashValue")
public func caseHashValue(_ tag: UInt8) -> Int { Int(tag).hashValue }

@_silgen_name("ftls1_tag_hashInto")
public func caseHashInto(_ hasher: inout Hasher, _ tag: UInt8) { hasher.combine(Int(tag)) }

@_silgen_name("ftls1_tag_rawHash")
public func caseRawHash(_ seed: Int, _ tag: UInt8) -> Int { Int(tag)._rawHashValue(seed: seed) }

// Materialized slices keep indices relative to the original string,
// even when splitting a slice or retaining empty subsequences.
@_silgen_name("ftls1_string_splitParts")
public func splitParts(_ text: String, _ separator: String, _ omit: Bool, _ origin: Int) -> ([String], [Int]) {
    let slices = text.split(separator: Character(separator), omittingEmptySubsequences: omit)
    return (slices.map(String.init), slices.map { origin + text.utf8.distance(from: text.startIndex, to: $0.startIndex) })
}

@_silgen_name("ftls1_string_splitOmitting")
public func splitOmitting(_ text: String, _ separator: String, _ omit: Bool) -> [String] {
    text.split(separator: Character(separator), omittingEmptySubsequences: omit).map(String.init)
}

@_silgen_name("ftls1_string_dropWhitespace")
public func dropWhitespace(_ text: String) -> (String, Int) {
    let slice = text.drop(while: \.isWhitespace)
    return (String(slice), text.utf8.distance(from: text.startIndex, to: slice.startIndex))
}

@_silgen_name("ftls1_string_dropping")
public func dropping(_ text: String, _ count: Int) -> (String, Int) {
    let slice = text.dropFirst(count)
    return (String(slice), text.utf8.distance(from: text.startIndex, to: slice.startIndex))
}

@_silgen_name("ftls1_string_lastRange")
public func lastRange(_ text: String, _ key: String) -> (Bool, Int, Int) {
    guard let range = text.ranges(of: key).last else { return (false, 0, 0) }
    return (true, text.utf8.distance(from: text.startIndex, to: range.lowerBound),
            text.utf8.distance(from: text.startIndex, to: range.upperBound))
}

@_silgen_name("ftls1_string_joinDroppingLast")
public func joinDroppingLast(_ values: [String], _ count: Int, _ separator: String) -> String {
    values.dropLast(count).joined(separator: separator)
}

@_silgen_name("ftls1_string_joinSuffix")
public func joinSuffix(_ values: [String], _ index: Int, _ separator: String) -> String {
    values[index...].joined(separator: separator)
}

@_silgen_name("ftls1_string_splitSlice")
public func splitSlice(_ text: String, _ separator: String) -> (Bool, String, Int) {
    guard let head = text.split(separator: Character(separator), maxSplits: 1).first else { return (false, "", 0) }
    return (true, String(head), text.utf8.distance(from: text.startIndex, to: head.startIndex))
}

@_silgen_name("ftls1_string_splitWhitespace")
public func splitWhitespace(_ text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace).map(String.init)
}

@_silgen_name("ftls1_string_prefix")
public func stringPrefix(_ text: String, _ count: Int) -> String { String(text.prefix(count)) }

@_silgen_name("ftls1_string_replacing")
public func replacingText(_ text: String, _ part: String, _ replacement: String) -> String {
    text.replacing(part, with: replacement)
}

@_silgen_name("ftls1_string_subset")
public func stringsSubset(_ a: [String], _ b: [String]) -> Bool {
    Set(a).isSubset(of: Set(b))
}

@_silgen_name("ftls1_string_setFromArray")
public func stringSetFromArray(_ values: [String]) -> Set<String> { Set(values) }

@_silgen_name("ftls1_string_setCopy")
public func stringSetCopy(_ values: Set<String>) -> Set<String> { values }

@_silgen_name("ftls1_string_setRelease")
public func stringSetRelease(_ values: consuming Set<String>) {}

@_silgen_name("ftls1_string_setContains")
public func stringSetContains(_ values: Set<String>, _ element: String) -> Bool { values.contains(element) }

@_silgen_name("ftls1_string_setCount")
public func stringSetCount(_ values: Set<String>) -> Int { values.count }

@_silgen_name("ftls1_string_setEqual")
public func stringSetEqual(_ a: Set<String>, _ b: Set<String>) -> Bool { a == b }

@_silgen_name("ftls1_string_nextCharacter")
public func nextCharacter(_ text: String, _ offset: Int) -> (String, Int) {
    let index = position(text, offset)
    guard index != text.endIndex else { return ("", -1) }
    return (String(text[index]), text.utf8.distance(from: text.startIndex, to: text.index(after: index)))
}

@_silgen_name("ftls1_string_previousCharacter")
public func previousCharacter(_ text: String, _ offset: Int) -> (String, Int) {
    let end = position(text, offset)
    guard end != text.startIndex else { return ("", -1) }
    let index = text.index(before: end)
    return (String(text[index]), text.utf8.distance(from: text.startIndex, to: index))
}

@_silgen_name("ftls1_string_sliceBounds")
public func sliceBounds(_ text: String, _ start: Int, _ end: Int, _ inclusive: Bool) -> String {
    let lower = position(text, start)
    let upper = position(text, end)
    return inclusive ? String(text[lower...upper]) : String(text[lower..<upper])
}

@_silgen_name("ftls1_string_isASCII")
public func characterASCII(_ text: String) -> Bool { Character(text).isASCII }

@_silgen_name("ftls1_string_isLetter")
public func characterLetter(_ text: String) -> Bool { Character(text).isLetter }

@_silgen_name("ftls1_string_isNumber")
public func characterNumber(_ text: String) -> Bool { Character(text).isNumber }

@_silgen_name("ftls1_string_limitedSplit")
public func limitedSplit(_ input: String, _ separator: String, _ limit: Int) -> [String] {
    input.split(separator: Character(separator), maxSplits: limit).map(String.init)
}

@_silgen_name("ftls1_string_characterAt")
public func characterAt(_ text: String, _ offset: Int) -> String {
    String(text[text.index(text.startIndex, offsetBy: offset)])
}

// The compiler materializes a contiguous run of Characters as a String.
// Array and ArraySlice indices count graphemes, independent of UTF-8 size.
@_silgen_name("ftls1_string_characterBounds")
public func characterBounds(_ text: String, _ start: Int, _ end: Int, _ inclusive: Bool) -> String {
    let lower = text.index(text.startIndex, offsetBy: start)
    let upper = text.index(text.startIndex, offsetBy: end)
    return inclusive ? String(text[lower...upper]) : String(text[lower..<upper])
}

@_silgen_name("ftls1_string_dropCharacters")
public func dropCharacters(_ text: String, _ count: Int) -> (String, Int) {
    let tail = text.dropFirst(count)
    return (String(tail), text.distance(from: text.startIndex, to: tail.startIndex))
}

@_silgen_name("ftls1_string_materializeSlice")
public func materializeSlice(_ text: consuming Substring) -> (String, Int) {
    (String(text), text.base.utf8.distance(from: text.base.startIndex, to: text.startIndex))
}

@_silgen_name("ftls1_string_lastIndex")
public func lastCharacterIndex(_ text: String, _ key: String) -> Int {
    guard let i = text.lastIndex(of: Character(key)) else { return -1 }
    return text.utf8.distance(from: text.startIndex, to: i)
}

@_silgen_name("ftls1_string_parseInt")
public func parseInt(_ text: String) -> (Bool, Int) {
    guard let number = Int(text) else { return (false, 0) }
    return (true, number)
}

@_silgen_name("ftls1_string_splitSlices")
public func splitSlices(_ text: String, _ separator: String) -> ([String], [Int]) {
    splitParts(text, separator, true, 0)
}
