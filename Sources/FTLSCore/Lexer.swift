struct Token {
    enum Kind {
        case identifier, integer, floating, string, delimitedString, interpolated, symbol, oper, end
    }

    var kind: Kind = .end
    var text = ""
    var offset = 0
    var newline = false
    var leadingSpace = false
    var trailingSpace = false
    var delimiter = StringDelimiter()
}

struct StringDelimiter {
    var pounds = 0
    var multiline = false
    var width: Int { pounds + (multiline ? 3 : 1) }
}

/// The source buffer cannot outlive NativeParser.parse's withUTF8 closure.
/// Keep just one token of lookahead. Text is materialized only for the current
/// token, with short ASCII lexemes stored in Swift's inline string buffer.
struct Lexer: ~Copyable {
    let file: SourceFile
    let bytes: UnsafeBufferPointer<UInt8>
    var position = 0
    var directives: [Directive] = []

    var followedByBrace: Bool {
        var distance = 0
        while space(peek(distance)) { distance += 1 }
        return peek(distance) == 123
    }

    func followedByColon() throws -> Bool {
        var probe = Lexer(file: file, bytes: bytes, position: position)
        _ = try probe.trivia()
        return probe.peek() == 58
    }

    func followedByIn() throws -> Bool {
        var probe = Lexer(file: file, bytes: bytes, position: position)
        let next = try probe.next()
        return next.kind == .identifier && next.text == "in"
    }

    var closesSubscript: Bool { peek() == 93 }

    @inline(__always)
    private func peek(_ distance: Int = 0) -> UInt8 {
        let i = position + distance
        return i < bytes.count ? bytes[i] : 0
    }

    var startsOptionalPostfix: Bool { peek() == 46 || peek() == 91 || peek() == 40 } // . [ (

    @inline(__always)
    private func space(_ byte: UInt8) -> Bool {
        byte == 32 || byte &- 9 <= 4
    }

    @inline(__always)
    private func letter(_ byte: UInt8) -> Bool {
        (byte | 32) &- 97 < 26 || byte == 95 || byte >= 128
    }

    @inline(__always)
    private func digit(_ byte: UInt8, radix: UInt8 = 10) -> Bool {
        byte &- 48 < min(radix, 10) || radix == 16 && (byte | 32) &- 97 < 6
    }

    @inline(__always)
    private func operatorByte(_ c: UInt8) -> Bool {
        switch c {
        case 33, 37, 38, 42, 43, 45, 47, 60...63, 94, 124, 126: true
        default: false
        }
    }

    private mutating func trivia() throws -> Bool {
        if position == 0 && peek() == 0xef && peek(1) == 0xbb && peek(2) == 0xbf {
            position = 3
        }
        var newline = false
        while position < bytes.count {
            let c = peek()
            if space(c) {
                newline = newline || c == 10 || c == 13
                position += 1
            } else if c == 47 && peek(1) == 47 {
                let start = position
                position += 2
                // Scan long comment bodies a vector at a time. The tail is
                // scalar, so unaligned loads never reach past the buffer.
                while bytes.count - position >= 16 {
                    let vector = UnsafeRawBufferPointer(bytes)
                        .loadUnaligned(fromByteOffset: position, as: SIMD16<UInt8>.self)
                    if any(vector .== 10) || any(vector .== 13) { break }
                    position += 16
                }
                while position < bytes.count && peek() != 10 && peek() != 13 { position += 1 }
                var p = start + 2
                while p < position && (bytes[p] == 32 || bytes[p] == 9 || bytes[p] == 47) { p += 1 }
                if p < position && (bytes[p] | 32 == 102 || bytes[p] >= 128),
                   let directive = Directive(offset: start, comment: String(decoding: bytes[start..<position], as: UTF8.self)) {
                    directives.append(directive)
                }
            } else if c == 47 && peek(1) == 42 {
                let start = position
                position += 2
                var depth = 1
                while depth > 0 {
                    guard position < bytes.count else { throw file.error(start, "unterminated block comment") }
                    if peek() == 47 && peek(1) == 42 {
                        depth += 1
                        position += 2
                    } else if peek() == 42 && peek(1) == 47 {
                        depth -= 1
                        position += 2
                    } else {
                        newline = newline || peek() == 10 || peek() == 13
                        position += 1
                    }
                }
            } else { break }
        }
        return newline
    }

    private mutating func digits(_ radix: UInt8) throws {
        guard digit(peek(), radix: radix) else {
            throw file.error(position, "expected base \(radix) digit")
        }
        repeat { position += 1 } while digit(peek(), radix: radix) || peek() == 95
    }

    private mutating func number() throws -> Token.Kind {
        var radix: UInt8 = 10
        if peek() == 48 {
            switch peek(1) {
            case 120: radix = 16
            case 111: radix = 8
            case 98: radix = 2
            default: break
            }
        }
        if radix != 10 { position += 2 }
        try digits(radix)
        var floating = false
        if (radix == 10 || radix == 16) && peek() == 46 && digit(peek(1), radix: radix) {
            floating = true
            position += 1
            try digits(radix)
        }
        if (radix == 10 && peek() | 32 == 101) || (radix == 16 && peek() | 32 == 112) {
            floating = true
            position += 1
            if peek() == 43 || peek() == 45 { position += 1 }
            try digits(10)
        } else if floating && radix == 16 {
            throw file.error(position, "expected exponent in hexadecimal floating literal")
        }
        if letter(peek()) || digit(peek()) { throw file.error(position, "invalid numeric literal") }
        return floating ? .floating : .integer
    }

    private func pounds(_ count: Int, after distance: Int) -> Bool {
        for i in 0..<count where peek(distance + i) != 35 { return false }
        return true
    }

    private mutating func quoted(_ delimiter: StringDelimiter, start: Int) throws -> Token.Kind {
        while position < bytes.count {
            switch peek() {
            case 34:
                if (!delimiter.multiline || (peek(1) == 34 && peek(2) == 34)),
                   pounds(delimiter.pounds, after: delimiter.multiline ? 3 : 1) {
                    position += delimiter.width
                    return delimiter.width == 1 ? .string : .delimitedString
                }
            case 10, 13:
                if !delimiter.multiline { throw file.error(start, "unterminated string literal") }
            case 92 where pounds(delimiter.pounds, after: 1):
                position += 1 + delimiter.pounds
                if peek() == 40 { position += 1; return .interpolated }
                guard position < bytes.count, delimiter.multiline || (peek() != 10 && peek() != 13) else {
                    throw file.error(start, "unterminated escape")
                }
            default: break
            }
            position += 1
        }
        throw file.error(start, "unterminated string literal")
    }

    /// Resume immediately after a parsed interpolation. The expression
    /// parser owns matching parentheses, including those in nested calls.
    mutating func stringTail(_ delimiter: StringDelimiter) throws -> Token {
        let start = position
        let kind = try quoted(delimiter, start: start - 1)
        let text = "\"" + String(decoding: bytes[start..<position], as: UTF8.self)
        return Token(kind: kind, text: text, offset: start - 1, delimiter: delimiter)
    }

    /// The condition pass has no expression parser to resume a suspended
    /// string. Match parentheses only in code, leaving quotes and comments
    /// to the normal lexer, even in inactive branches.
    mutating func skipInterpolations(_ first: Token) throws {
        var frames = [(delimiter: first.delimiter, depth: 1)]
        while let frame = frames.last {
            let token = try next()
            let i = frames.count - 1
            if token.kind == .end { throw file.error(first.offset, "unterminated interpolation") }
            if token.kind == .interpolated {
                guard frames.count < 64 else { throw file.error(token.offset, "excessive string nesting") }
                frames.append((token.delimiter, 1))
            } else if token.text == "(" {
                frames[i].depth += 1
            } else if token.text == ")" {
                if frame.depth > 1 { frames[i].depth -= 1 }
                else if try stringTail(frame.delimiter).kind != .interpolated { frames.removeLast() }
            }
        }
    }

    mutating func next() throws -> Token {
        let previous = position
        let newline = try trivia()
        let start = position
        if start == bytes.count { return Token(offset: start, newline: newline) }
        let c = peek()
        let kind: Token.Kind
        var delimiter = StringDelimiter()
        if c == 36 && (peek(1) == 48 || peek(1) == 49) && !digit(peek(2)) && !letter(peek(2)) {
            position += 2
            kind = .symbol
        } else if letter(c) {
            repeat { position += 1 } while letter(peek()) || digit(peek())
            kind = .identifier
        } else if c == 96 {
            // Escaped names are still unsupported. Diagnose spelling before
            // returning the opening delimiter as a separate symbol.
            position += 1
            var end = position
            while end < bytes.count && (letter(bytes[end]) || digit(bytes[end])) { end += 1 }
            if end < bytes.count && bytes[end] == 96 {
                try file.checkIdentifierSpelling(String(decoding: bytes[start...end], as: UTF8.self), at: start)
            }
            kind = .symbol
        } else if digit(c) {
            kind = try number()
        } else if c == 34 || c == 35 {
            while peek() == 35 { position += 1 }
            if peek() == 34 {
                delimiter = StringDelimiter(pounds: position - start, multiline: peek(1) == 34 && peek(2) == 34)
                position = start + delimiter.width
                kind = try quoted(delimiter, start: start)
            } else {
                kind = .symbol
            }
        } else if c == 46 && peek(1) == 46 && (peek(2) == 60 || peek(2) == 46) {
            position += 3
            kind = .oper
        } else if operatorByte(c) {
            repeat { position += 1 } while operatorByte(peek())
                && !(peek() == 47 && (peek(1) == 47 || peek(1) == 42))
            kind = .oper
        } else {
            position += 1
            kind = .symbol
        }
        let text = String(decoding: bytes[start..<position], as: UTF8.self)
        if kind == .identifier && !text.utf8.allSatisfy({ $0 < 128 }) {
            try file.checkIdentifierSpelling(text, at: start)
            var offset = start
            for scalar in text.unicodeScalars {
                let valid = offset == start ? scalar.properties.isXIDStart : scalar.properties.isXIDContinue
                if !valid && scalar != "_" {
                    throw file.error(offset, "unsupported character in identifier")
                }
                offset += scalar.utf8.count
            }
        }
        let after = peek()
        let trailing = space(after) || after == 47 && (peek(1) == 47 || peek(1) == 42)
        return Token(kind: kind, text: text, offset: start, newline: newline,
                     leadingSpace: start > previous, trailingSpace: trailing, delimiter: delimiter)
    }
}
