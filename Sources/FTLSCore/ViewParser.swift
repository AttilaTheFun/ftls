/// Restricted parsing entry point for stateless View declarations. The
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
            while try take("private") {
                try require("let")
                let property = try name()
                guard property.text != "body", constants[property.text] == nil else {
                    throw error("duplicate view property")
                }
                try require("=")
                guard token.kind == .string else { throw error("expected a literal string property") }
                constants[property.text] = tree.append(.string, at: token.offset, text: token.text)
                try advance()
                try separator(atTopLevel: true)
            }
            try require("var")
            try require("body")
            try require(":")
            try require("some")
            try require("View")
            let body = try block()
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
