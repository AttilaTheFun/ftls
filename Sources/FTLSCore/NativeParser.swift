/// Streaming parser for the FTLS language subset.
public struct NativeParser: SourceParser {
    public init() {}

    public func parse(_ file: SourceFile) throws -> FileTree {
        var source = file.source
        guard source.utf8.count < Int(UInt32.max) else {
            throw file.error(0, "source exceeds 32-bit offset limit")
        }
        return try source.withUTF8 { bytes in
            var parser = Parser(lexer: Lexer(file: file, bytes: bytes), tree: FileTree(file: file))
            try parser.parse()
            return parser.tree
        }
    }
}

private struct Expression {
    let id: NodeID
    var height = 1
}

private struct Parser: ~Copyable {
    var lexer: Lexer
    var tree: FileTree
    var token = Token()
    var nesting = 0

    func error(_ message: String) -> CompilerDiagnostic { tree.file.error(token.offset, message) }

    @inline(__always)
    mutating func advance() throws { token = try lexer.next() }

    @inline(__always)
    mutating func take(_ text: String) throws -> Bool {
        guard token.text == text else { return false }
        try advance()
        return true
    }

    mutating func require(_ text: String) throws {
        if try !take(text) { throw error("expected '\(text)'") }
    }

    mutating func name() throws -> Token {
        let result = token
        guard result.kind == .identifier else { throw error("expected an identifier") }
        switch result.text {
        case "_", "func", "true", "false", "if", "else", "while", "return", "var", "let",
             "struct", "extension", "class", "import", "for", "do", "throw", "public", "nil",
             "switch", "break", "continue", "guard", "defer", "in", "case", "as", "is":
            throw error("expected an identifier")
        default: break
        }
        try advance()
        return result
    }

    mutating func parse() throws {
        try advance()
        while token.kind != .end {
            _ = try take("public")
            try require("func")
            let fn = try name()
            try require("(")
            var parameters: [NodeID] = []
            if try !take(")") {
                repeat {
                    try require("_")
                    let parameter = try name()
                    try require(":")
                    let type = try typeNode()
                    parameters.append(tree.append(.parameter, at: parameter.offset, text: parameter.text,
                                                  children: [type]))
                } while try take(",") && token.text != ")"
                try require(")")
            }
            let result = try take("->") ? name().text : "Void"
            let body = try block()
            tree.functions.append(Function(name: fn.text, offset: fn.offset, parameters: parameters,
                                           result: result, body: body))
            try separator(atTopLevel: true)
        }
    }

    mutating func separator(atTopLevel: Bool = false) throws {
        if try take(";") { return }
        if token.newline || (atTopLevel ? token.kind == .end : token.text == "}") { return }
        throw error("expected newline or ';' before '\(token.text)'")
    }

    mutating func typeNode() throws -> NodeID {
        let type = try name()
        return tree.append(.reference, at: type.offset, text: type.text)
    }

    mutating func block() throws -> NodeID {
        let start = token.offset
        guard nesting < 64 else { throw error("block nesting exceeds 64 levels") }
        nesting += 1
        defer { nesting -= 1 }
        try require("{")
        var statements: [NodeID] = []
        while try !take("}") {
            guard token.kind != .end else { throw error("expected '}'") }
            statements.append(try statement())
            try separator()
        }
        return tree.append(.block, at: start, children: statements)
    }

    mutating func statement() throws -> NodeID {
        let first = token
        switch first.text {
        case "var", "let":
            try advance()
            let binding = try name()
            guard try take(":") else { throw error("Explicit requires a type annotation") }
            let type = try typeNode()
            if token.text == "=" && token.leadingSpace != token.trailingSpace {
                throw error("inconsistent whitespace around '='")
            }
            try require("=")
            let rhs = try expression().id
            return tree.append(first.text == "var" ? .variable : .constant, at: binding.offset,
                               text: binding.text, children: [type, rhs])
        case "return":
            try advance()
            var values: [NodeID] = []
            if token.text != "}" && token.text != ";" { values.append(try expression().id) }
            return tree.append(.exit, at: first.offset, children: values)
        case "if", "while":
            try advance()
            let condition = try expression().id
            let body = try block()
            var parts = [condition, body]
            if first.text == "if", try take("else") { parts.append(try block()) }
            return tree.append(first.text == "if" ? .branch : .loop, at: first.offset, children: parts)
        default: return try expression().id
        }
    }

    private func precedence(_ text: String) -> Int {
        switch text {
        case "=": 1
        case "||": 2
        case "&&": 3
        case "==", "!=", ">", "<", ">=", "<=": 4
        case "+", "-", "&+", "&-": 5
        case "*", "/", "%", "&*": 6
        default: 0
        }
    }

    mutating func expression(_ minimum: Int = 1) throws -> Expression {
        guard nesting < 65 else { throw error("expression exceeds 64 levels") }
        nesting += 1
        defer { nesting -= 1 }
        var result = try primary()
        var compared = false
        while token.kind == .oper {
            if token.newline && !token.trailingSpace && (token.text == "-" || token.text == "!") { break }
            let op = token
            let rank = precedence(op.text)
            guard rank != 0 else { throw error("unsupported operator '\(op.text)'") }
            if rank < minimum { break }
            if op.leadingSpace != op.trailingSpace {
                throw error("inconsistent whitespace around '\(op.text)'")
            }
            if rank == 4 && compared { throw error("comparison operators are non-associative") }
            compared = rank == 4
            try advance()
            let rhs = try expression(rank + 1)
            let height = max(result.height, rhs.height) + 1
            guard height <= 64 else { throw error("expression exceeds 64 levels") }
            result = Expression(id: tree.append(rank == 1 ? .assign : .binary, at: op.offset,
                                                text: op.text, children: [result.id, rhs.id]), height: height)
        }
        return result
    }

    mutating func primary() throws -> Expression {
        let first = token
        let kind: Operation
        switch first.kind {
        case .integer: kind = .integer
        case .floating: kind = .floating
        case .identifier:
            if first.text == "true" || first.text == "false" {
                kind = .boolean
            } else {
                _ = try name()
                if !token.newline, try take("(") {
                    var args: [NodeID] = []
                    var height = 1
                    if try !take(")") {
                        repeat {
                            let arg = try expression()
                            height = max(height, arg.height + 1)
                            args.append(arg.id)
                        } while try take(",") && token.text != ")"
                        try require(")")
                    }
                    guard height <= 64 else { throw error("expression exceeds 64 levels") }
                    return Expression(id: tree.append(.call, at: first.offset, text: first.text,
                                                      children: args), height: height)
                }
                return Expression(id: tree.append(.reference, at: first.offset, text: first.text))
            }
        case .symbol where first.text == "(":
            try advance()
            let inner = try expression()
            try require(")")
            return inner
        case .oper where first.text == "-" || first.text == "!":
            guard !first.trailingSpace else { throw error("unexpected space after prefix operator") }
            try advance()
            let rhs = try expression(7)
            guard rhs.height < 64 else { throw error("expression exceeds 64 levels") }
            return Expression(id: tree.append(.prefix, at: first.offset, text: first.text, children: [rhs.id]),
                              height: rhs.height + 1)
        default: throw error("expected expression, found '\(first.text)'")
        }
        try advance()
        return Expression(id: tree.append(kind, at: first.offset, text: first.text))
    }
}
