/// The WASI SDK used for package compilation. Presence is a conditional
/// compilation fact, independent of which declarations FTLS implements.
@_spi(PackageViews)
public enum WasmSDK {
    public static let tag = "isomer-6.4.2.12"
    public static let sha256 = "889b89e160f46481feb08c51e62d373bd8610fded4ea6798c514edfb9f64cb3b"
    public static let modules: Set<String> = [
        "CoreGraphics", "Foundation", "FoundationEssentials", "FoundationNetworking",
        "FoundationInternationalization", "IsomerFoundationInternationalization",
        "WASILibc", "IsomerDispatchTime", "Observation",
    ]
}

/// File-local Swift compilation conditions. An immutable configuration
/// belongs to one parser and therefore to one incremental session.
public struct ConditionalParser: SourceParser {
    let parser: any SourceParser
    let os: String
    let architecture: String
    let modules: Set<String>
    let defines: Set<String>

    public init(_ parser: any SourceParser = NativeParser(), os: String, architecture: String,
                modules: Set<String> = [], defines: Set<String> = []) {
        self.parser = parser
        self.os = os
        self.architecture = architecture
        self.modules = modules.union(["Swift"])
        self.defines = defines
    }

    public func parse(_ file: SourceFile) throws -> FileTree {
        try parser.parse(activeSource(file))
    }

    func activeSource(_ file: SourceFile) throws -> SourceFile {
        try classifiedSource(file).file
    }

    /// Record the first condition that cannot justify omitting an entire
    /// snapshot source. The caller knows whether any declarations survived.
    func classifiedSource(_ file: SourceFile) throws -> (file: SourceFile, restricted: Int?) {
        guard file.source.utf8.contains(35) else { return (file, nil) }
        var text = file.source
        return try text.withUTF8 { bytes in
            var scanner = Conditions(config: self, lexer: Lexer(file: file, bytes: bytes))
            let active = try scanner.mask()
            return (SourceFile(name: file.name, source: active), scanner.restricted)
        }
    }
}

private struct Conditions: ~Copyable {
    struct Branch {
        var parent: Bool
        var taken: Bool
        var fallback = false
        var offset: Int
    }

    let config: ConditionalParser
    var lexer: Lexer
    var token = Token()
    var branches: [Branch] = []
    var restricted: Int?

    func error(_ message: String) -> CompilerDiagnostic { lexer.file.error(token.offset, message) }

    mutating func take(_ word: String) throws -> Bool {
        guard !token.newline, token.text == word else { return false }
        token = try lexer.next()
        return true
    }

    mutating func atom(_ depth: Int) throws -> Bool {
        guard depth < 32 else { throw error("compilation condition exceeds 32 levels") }
        if try take("!") { return try !atom(depth + 1) }
        if try take("(") {
            let result = try expression(depth + 1)
            guard try take(")") else { throw error("expected ')'") }
            return result
        }
        guard token.kind == .identifier, !token.newline else { throw error("expected a compilation condition") }
        let name = token.text
        let start = token.offset
        token = try lexer.next()
        guard try take("(") else {
            if restricted == nil { restricted = start }
            if name == "true" { return true }
            if name == "false" { return false }
            return config.defines.contains(name)
        }
        guard token.kind == .identifier, !token.newline else { throw error("expected condition argument") }
        let argument = token.text
        token = try lexer.next()
        guard try take(")") else { throw error("expected ')'") }
        switch name {
        case "os":
            if restricted == nil, !["WASI", "Linux", "Windows", "macOS", "iOS", "tvOS",
                                    "watchOS", "visionOS", "Android", "FreeBSD", "OpenBSD"].contains(argument) {
                restricted = start
            }
            return config.os == argument
        case "arch":
            if restricted == nil { restricted = start }
            return config.architecture == argument
        case "canImport": return config.modules.contains(argument)
        default: throw error("unsupported compilation condition '\(name)'")
        }
    }

    mutating func conjunction(_ depth: Int) throws -> Bool {
        var result = try atom(depth)
        while try take("&&") {
            let value = try atom(depth)
            result = result && value
        }
        return result
    }

    mutating func expression(_ depth: Int) throws -> Bool {
        var result = try conjunction(depth)
        while try take("||") {
            let value = try conjunction(depth)
            result = result || value
        }
        return result
    }

    // Keep UTF-8 offsets, LF/CR line boundaries and original byte columns.
    // Lex comments and strings even while disabled. Unsupported lexemes
    // still diagnose, so a delimiter cannot secretly enable another arm.
    mutating func mask() throws -> String {
        var result = Array(lexer.bytes)
        var inactive: Int?
        var first = true
        token = try lexer.next()
        while token.kind != .end {
            if token.text != "#" || (!first && !token.newline) {
                first = false
                if token.kind == .interpolated { try lexer.skipInterpolations(token) }
                token = try lexer.next()
                continue
            }
            first = false
            let start = token.offset
            token = try lexer.next()
            guard !token.newline else { throw error("expected a directive") }
            let word = token.text
            guard ["if", "elseif", "else", "endif"].contains(word) else { continue }
            token = try lexer.next()
            let enabled: Bool
            switch word {
            case "if":
                guard branches.count < 64 else { throw error("conditional nesting exceeds 64 levels") }
                let selected = try expression(0)
                branches.append(Branch(parent: inactive == nil, taken: selected, offset: start))
                enabled = inactive == nil && selected
            case "endif":
                guard let last = branches.popLast() else { throw error("unexpected #endif") }
                enabled = last.parent
            default:
                guard var last = branches.popLast(), !last.fallback else { throw error("unexpected #\(word)") }
                last.fallback = word == "else"
                let selected = last.fallback ? true : try expression(0)
                enabled = last.parent && !last.taken && selected
                last.taken = last.taken || selected
                branches.append(last)
            }
            guard token.newline || token.kind == .end else { throw error("unexpected token after #\(word)") }
            if enabled {
                var end = start
                while end < result.count && result[end] != 10 && result[end] != 13 { end += 1 }
                for i in (inactive ?? start)..<end where result[i] != 10 && result[i] != 13 { result[i] = 32 }
                inactive = nil
            } else if inactive == nil { inactive = start }
        }
        if let last = branches.last { throw lexer.file.error(last.offset, "missing #endif") }
        return String(decoding: result, as: UTF8.self)
    }
}
