@testable import FTLSCore
import Testing

@Test func controlBlocksWithBuilderClosuresEnabled() throws {
    let file = SourceFile(name: "Control.swift", source: """
        func control(_ flag: Bool, _ x: Bool) -> Int {
            if flag { return 1 }
            while x { return 2 }
            return 0
        }
        """)
    let regular = try NativeParser().parse(file)
    var source = file.source
    let builders = try source.withUTF8 { bytes in
        var parser = Parser(lexer: Lexer(file: file, bytes: bytes), tree: FileTree(file: file))
        parser.builderClosures = true
        try parser.parse()
        return parser.tree
    }
    for tree in [regular, builders] {
        let function = try #require(tree.functions.first)
        let statements = Array(tree.children(function.body))
        try #require(statements.map { tree[$0].kind } == [.branch, .loop, .exit])
        for (index, name) in ["flag", "x"].enumerated() {
            let parts = Array(tree.children(statements[index]))
            try #require(parts.map { tree[$0].kind } == [.reference, .block])
            #expect(tree.text(parts[0]) == name)
            let result = try #require(tree.children(parts[1]).first)
            #expect(tree[result].kind == .exit)
            let value = try #require(tree.children(result).first)
            #expect(tree.text(value) == String(index + 1))
        }
    }
}
