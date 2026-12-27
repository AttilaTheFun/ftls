/// A subset of the Swift 5 stable mangling grammar for ordinary global
/// functions. A nil result means the symbol must be supplied explicitly.
/// See swiftlang/swift docs/ABI/Mangling.rst, Identifiers and Entities.
public enum SwiftSymbol {
    public static func function(module: String, name: String, labels: [String],
                                parameters: [String], result: String) -> String? {
        guard labels.count == parameters.count, parameters.count <= 16,
              isIdentifier(module), isIdentifier(name), module != "Swift", module != "_", name != "_",
              labels.allSatisfy(isIdentifier), result == "Void" || standard(result) != nil else { return nil }
        var words = Words()
        guard let context = words.encode(module), let identifier = words.encode(name) else { return nil }
        var text = "$s" + context + identifier
        if !parameters.isEmpty {
            if labels.allSatisfy({ $0 == "_" }) { text += "y" }
            else {
                for label in labels {
                    if label == "_" { text += "_" }
                    else if let encoded = words.encode(label) { text += encoded }
                    else { return nil }
                }
            }
        }
        var types: [String] = []
        if result == "Void" { text += "y" }
        else { types.append(result) }
        if let first = parameters.first {
            types.append(first)
            guard let head = substitutions(types) else { return nil }
            text += head
            // Swift encodes a single labeled argument as a one-element tuple.
            if parameters.count > 1 || labels[0] != "_" {
                guard let tail = substitutions(parameters.dropFirst()) else { return nil }
                text += "_" + tail + "t"
            }
        } else {
            text += (substitutions(types) ?? "") + "y"
        }
        return text + "F"
    }

    private static func standard(_ type: String) -> String? {
        switch type {
        case "Int": "i"
        case "UInt": "u"
        case "Float": "f"
        case "Double": "d"
        case "Bool": "b"
        default: nil
        }
    }

    private static func substitutions(_ types: some Sequence<String>) -> String? {
        var last = "", count = 0, text = ""
        func flush() -> String { count == 0 ? "" : "S" + (count == 1 ? "" : String(count)) + last }
        for type in types {
            guard let code = standard(type) else { return nil }
            if code != last {
                text += flush()
                last = code
                count = 0
            }
            count += 1
        }
        return text + flush()
    }

    private struct Words {
        var seen = Set<String>()
        var words: [String: Int] = [:]

        mutating func encode(_ identifier: String) -> String? {
            // Complete identifier substitutions use a different table.
            guard seen.insert(identifier).inserted else { return nil }
            let bytes = Array(identifier.utf8)
            var references: [(Range<Int>, Int)] = []
            var i = 0
            func upper(_ c: UInt8) -> Bool { (65...90).contains(c) }
            while i < bytes.count {
                guard bytes[i] != 95, !(48...57).contains(bytes[i]) else { i += 1; continue }
                let start = i
                i += 1
                while i < bytes.count && bytes[i] != 95 && (!upper(bytes[i]) || upper(bytes[i - 1])) { i += 1 }
                guard i - start >= 2 else { continue }
                let word = String(decoding: bytes[start..<i], as: UTF8.self)
                if let known = words[word] { references.append((start..<i, known)) }
                else if words.count < 26 { words[word] = words.count }
            }
            var output = references.isEmpty ? "" : "0"
            var start = 0
            func literal(_ range: Range<Int>) -> String {
                range.isEmpty ? "" : String(range.count) + String(decoding: bytes[range], as: UTF8.self)
            }
            for (n, replacement) in references.enumerated() {
                output += literal(start..<replacement.0.lowerBound)
                let offset = n == references.count - 1 ? 65 : 97
                output.unicodeScalars.append(Unicode.Scalar(UInt8(offset + replacement.1)))
                start = replacement.0.upperBound
            }
            return output + (start == bytes.count ? "0" : literal(start..<bytes.count))
        }
    }
}
