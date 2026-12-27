/// Restricted parsing entry point for View declarations. The
/// host still provides the View conformance and metadata. Each body is
/// compiled as a synchronous function taking a borrowed builder context.
public struct ViewParser: SourceParser {
    public init() {}

    public func parse(_ file: SourceFile) throws -> FileTree {
        var source = file.source
        guard source.utf8.count < Int(UInt32.max) else { throw file.error(0, "source exceeds 32-bit offset limit") }
        return try source.withUTF8 { bytes in
            var parser = Parser(lexer: Lexer(file: file, bytes: bytes), tree: FileTree(file: file))
            parser.builderClosures = true
            parser.tree.needsValues = true
            parser.tree.viewBodies = true
            try parser.parseViews()
            parser.tree.directives = parser.lexer.directives
            return parser.tree
        }
    }
}

extension Parser {
    mutating func parseViews() throws {
        try advance()
        try require("import")
        let offset = token.offset
        try require("SwiftUI")
        try separator(atTopLevel: true)
        let module = tree.append(.reference, at: offset, text: "FTLSViewRuntime")
        tree.moduleImports.append(module)
        repeat {
            try require("struct")
            let view = try name()
            try require(":")
            try require("View")
            try require("{")
            var constants = [String: NodeID]()
            var states = [String]()
            var names: Set<String> = ["body"]
            while token.text == "private" || token.text == "@" {
                let state = try take("@")
                if state { try require("State") }
                try require("private")
                try require(state ? "var" : "let")
                let property = try name()
                guard names.insert(property.text).inserted else {
                    throw error("duplicate view property")
                }
                if state, try take(":") { try require("Bool") }
                try require("=")
                if state {
                    guard token.text == "true" || token.text == "false" else {
                        throw error("expected a Boolean literal for @State")
                    }
                    // The host initializes and owns the property wrapper.
                    states.append(property.text)
                } else {
                    guard token.kind == .string else { throw error("expected a literal string property") }
                    constants[property.text] = tree.append(.string, at: token.offset, text: token.text)
                }
                try advance()
                try separator(atTopLevel: true)
            }
            try require("var")
            try require("body")
            try require(":")
            try require("some")
            try require("View")
            let body = try block()
            if !states.isEmpty { tree.viewBoolStates[body] = states }
            if !constants.isEmpty { tree.viewStrings[body] = constants }
            let type = tree.append(.reference, at: view.offset, text: "UInt")
            let parameter = tree.append(.parameter, at: view.offset, text: "context", children: [type])
            tree.functions.append(.init(name: "ftlsBody" + view.text, offset: view.offset,
                                        parameters: [parameter], result: "Void", body: body,
                                        endOffset: blockEnd, isPublic: true))
            try require("}")
            try separator(atTopLevel: true)
        } while token.kind != .end
    }
}
