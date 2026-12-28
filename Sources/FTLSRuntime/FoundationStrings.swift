import Foundation

@_silgen_name("ftls1_string_trimWhitespace")
public func trimWhitespace(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
}

@_silgen_name("ftls1_string_percentEncode")
public func percentEncode(_ text: String, _ additional: String) -> String? {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: additional)
    return text.addingPercentEncoding(withAllowedCharacters: allowed)
}

@_silgen_name("ftls1_string_percentDecode")
public func percentDecode(_ text: String) -> String? { text.removingPercentEncoding }

@_silgen_name("ftls1_string_replaceOccurrences")
public func replaceOccurrences(_ text: String, _ part: String, _ replacement: String) -> String {
    text.replacingOccurrences(of: part, with: replacement)
}
