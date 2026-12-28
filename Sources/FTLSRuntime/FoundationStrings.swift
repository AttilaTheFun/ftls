import Foundation

@_silgen_name("ftls1_string_trimWhitespace")
public func trimWhitespace(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
}
