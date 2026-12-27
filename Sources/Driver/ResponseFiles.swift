import Foundation
import ArgumentParser

enum ResponseFiles {
    // Bazel writes shell-quoted strings. Never expand variables, globs or
    // command substitutions. Treat a quoted empty argument as an argument.
    static func split(_ text: String, path: String) throws -> [String] {
        var items: [String] = []
        var word = ""
        var quote: Character?
        var escape = false
        var started = false
        for character in text {
            if escape {
                if !character.isNewline { word.append(character) }
                escape = false
            } else if character == "\\" && quote != "'" {
                escape = true
                started = true
            } else if let end = quote {
                if character == end { quote = nil }
                else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { items.append(word) }
                word = ""
                started = false
            } else {
                started = true
                word.append(character)
            }
        }
        guard quote == nil && !escape && !text.utf8.contains(0) else {
            throw ValidationError("malformed response file \(path)")
        }
        if started { items.append(word) }
        return items
    }

    static func expand(_ args: [String]) throws -> [String] {
        var files = Set<String>()
        var result: [String] = []
        var bytes = 0
        func visit(_ args: [String]) throws {
            for arg in args {
                if arg.hasPrefix("@@") {
                    result.append(String(arg.dropFirst()))
                } else if arg.hasPrefix("@") {
                    let url = URL(fileURLWithPath: String(arg.dropFirst())).standardizedFileURL.resolvingSymlinksInPath()
                    guard files.count < 32 && files.insert(url.path).inserted else {
                        throw ValidationError("recursive or deeply nested response file \(arg)")
                    }
                    let text = try String(contentsOf: url, encoding: .utf8)
                    bytes += text.utf8.count
                    guard bytes <= 64 * 1024 * 1024 else { throw ValidationError("response files exceed 64 MiB") }
                    try visit(split(text, path: url.path))
                    files.remove(url.path)
                } else {
                    result.append(arg)
                }
            }
        }
        try visit(args)
        return result
    }
}
