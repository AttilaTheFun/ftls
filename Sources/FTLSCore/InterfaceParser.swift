/// Declaration-only input from the Swift text interface format. Keep it
/// separate from FileTree so a signature can never be compiled as a body.
public struct FunctionPrototype: Sendable {
    public let name: String
    public let offset: Int
    public let labels: [String]
    public let parameters: [String]
    public let result: String
    public let symbol: String?
    public let enumOwner: String?
    public let stored: Bool

    public static func parse(_ file: SourceFile) throws -> [Self] {
        var text = file.source
        return try text.withUTF8 { bytes in
            var reader = InterfaceReader(lexer: Lexer(file: file, bytes: bytes))
            return try reader.read()
        }
    }
}

/// Signature lookup in an already type-checked dependency. No body here
/// enters a FileTree or contributes code to the consuming module.
public enum StockDeclaration {
    /// Check every file selected by the action, including files outside
    /// the supported declaration subset. An occurrence in another file
    /// may be an extension or a conflicting declaration.
    public static func mentions(_ owner: String, in file: SourceFile) throws -> Bool {
        var source = file.source
        return try source.withUTF8 { bytes in
            var lexer = Lexer(file: file, bytes: bytes)
            var declaresType = false
            var found = false
            while true {
                let token = try lexer.next()
                if token.kind == .end { return found }
                if token.kind == .interpolated { try lexer.skipInterpolations(token) }
                if token.text == "`" { continue }
                if declaresType, ["String", "MainActor", "Optional", "Swift", "_Concurrency"].contains(token.text) {
                    throw file.error(token.offset, "shadowed stock declaration type '\(token.text)'")
                }
                declaresType = ["typealias", "enum", "struct", "protocol", "class", "actor", "macro"].contains(token.text)
                if token.kind == .identifier && token.text == owner { found = true }
            }
        }
    }

    public static func reexport(_ file: SourceFile) throws -> String? {
        var source = file.source
        return try source.withUTF8 { bytes in
            var reader = InterfaceReader(lexer: Lexer(file: file, bytes: bytes))
            try reader.advance()
            guard try reader.take("@"), try reader.take("_exported") else { return nil }
            try reader.require("import")
            let name = try reader.name()
            guard reader.token.kind == .end else { throw file.error(0, "expected a single module re-export") }
            return name
        }
    }

    public static func isolatedText(_ file: SourceFile, owner: String, name: String) throws {
        var source = file.source
        try source.withUTF8 { bytes in
            var reader = InterfaceReader(lexer: Lexer(file: file, bytes: bytes))
            try reader.advance()
            while try reader.take("import") { _ = try reader.name() }
            let isolated = try reader.take("@")
            if isolated { try reader.require("MainActor") }
            try reader.require("public")
            try reader.require("enum")
            try reader.require(owner)
            try reader.require("{")
            if !isolated {
                try reader.require("@")
                try reader.require("MainActor")
            }
            for word in ["public", "static", "var", name, ":", "String", "?", "{"] { try reader.require(word) }
            for accessor in ["get", "set"] {
                try reader.require(accessor)
                try reader.require("{")
                var depth = 1
                while depth > 0 {
                    guard reader.token.kind != .end else { throw file.error(0, "unterminated accessor") }
                    if reader.token.kind == .interpolated { try reader.lexer.skipInterpolations(reader.token) }
                    if reader.token.text == "{" { depth += 1 }
                    if reader.token.text == "}" { depth -= 1 }
                    try reader.advance()
                }
            }
            try reader.require("}")
            try reader.require("}")
            guard reader.token.kind == .end else { throw file.error(0, "unexpected additional declaration") }
        }
    }
}

private struct InterfaceReader: ~Copyable {
    var lexer: Lexer
    var token = Token()

    mutating func advance() throws { token = try lexer.next() }

    mutating func take(_ text: String) throws -> Bool {
        guard token.text == text else { return false }
        try advance()
        return true
    }

    mutating func require(_ text: String) throws {
        guard try take(text) else {
            throw lexer.file.error(token.offset, "expected '\(text)' in Swift interface")
        }
    }

    mutating func name() throws -> String {
        let escaped = try take("`")
        guard token.kind == .identifier else { throw lexer.file.error(token.offset, "expected an identifier") }
        let result = token.text
        try advance()
        if escaped { try require("`") }
        return result
    }

    mutating func nominalType() throws -> String {
        // Swift 6.4 prints module-qualified names as Swift::Int.
        // Accept older interfaces and our own spelling as well.
        if try take("Swift"), try !take(".") {
            try require(":")
            try require(":")
        }
        var text = try name()
        if text == "Unicode" {
            try require(".")
            try require("Scalar")
            text += ".Scalar"
        }
        return text
    }

    mutating func type() throws -> String {
        let collection = try take("[")
        var text = try nominalType()
        if collection {
            if try take(":") { text += ":" + (try nominalType()) }
            try require("]")
            text = "[" + text + "]"
        }
        if try take("?") { text += "?" }
        return text
    }

    mutating func read() throws -> [FunctionPrototype] {
        try advance()
        var functions: [FunctionPrototype] = []
        var owner: String?
        var namespaces: Set<String> = []
        while token.kind != .end {
            let offset = token.offset
            if let current = owner, try take("}") {
                guard functions.last?.enumOwner == current else {
                    throw lexer.file.error(offset, "expected a public static member")
                }
                owner = nil
                continue
            }
            if owner == nil, try take("import") {
                let module = try name()
                guard ["Swift", "SwiftOnoneSupport", "_Concurrency", "_StringProcessing",
                       "_SwiftConcurrencyShims", "_Builtin_float", "_SwiftConcurrency"].contains(module) else {
                    throw lexer.file.error(offset, "unexpected interface dependency '\(module)'")
                }
                continue
            }
            var symbol: String?
            if try take("@") {
                try require("_silgen_name")
                try require("(")
                guard token.kind == .string else { throw lexer.file.error(token.offset, "expected a symbol") }
                symbol = String(token.text.dropFirst().dropLast())
                try advance()
                try require(")")
            }
            try require("public")
            if owner == nil, symbol == nil, try take("enum") {
                let type = try name()
                guard namespaces.insert(type).inserted else {
                    throw lexer.file.error(offset, "duplicate enum declaration")
                }
                try require("{")
                owner = type
                continue
            }
            if owner != nil { try require("static") }
            if let owner, symbol == nil, try take("let") {
                let property = try name()
                try require(":")
                let result = try type()
                functions.append(.init(name: property, offset: offset, labels: [], parameters: [],
                                       result: result, symbol: nil, enumOwner: owner, stored: true))
            } else {
                try require("func")
                let function = try name()
                try require("(")
                var labels: [String] = [], types: [String] = []
                if try !take(")") {
                    repeat {
                        labels.append(try name())
                        if token.text != ":" { _ = try name() }
                        try require(":")
                        types.append(try type())
                    } while try take(",")
                    try require(")")
                }
                let output = try take("->") ? type() : "Void"
                functions.append(.init(name: function, offset: offset, labels: labels, parameters: types,
                                       result: output, symbol: symbol, enumOwner: owner, stored: false))
            }
            if token.kind != .end && !token.newline && !(owner != nil && token.text == "}") { throw lexer.file.error(token.offset, "unexpected declaration suffix") }
        }
        guard owner == nil else { throw lexer.file.error(token.offset, "unclosed enum in Swift interface") }
        return functions
    }
}
