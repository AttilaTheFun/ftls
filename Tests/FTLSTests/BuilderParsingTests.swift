import Foundation
import struct FTLS.Compiler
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

private let translationProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct TranslationProbe: View {
        @State private var count = 0
        @State private var offset = CGSize.zero
        var body: some View {
            VStack {
                Text("\(count)").offset(x: offset.width, y: offset.height)
                Button("Next") { count += 1 }
            }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { sample in
                        let dx = sample.translation.width
                        let dy = sample.translation.height
                        offset = CGSize(width: dx, height: dy)
                    }
                    .onEnded { finished in
                        if abs(finished.translation.width) >= 20 {
                            count += 1
                        }
                        offset = .zero
                    }
            )
        }
    }
    """#

@Test func chainedMemberClosures() throws {
    let parser = LiveViewParser(snapshot: true)
    for separator in [" in", " /* sample */ in", "\n in"] {
        let source = translationProbe.replacingOccurrences(of: "sample in", with: "sample" + separator)
        let tree = try parser.parse(SourceFile(name: "Translation.swift", source: source))
        let root = try #require(tree.liveView?.body)
        let invocation = try #require(tree.children(root).first)
        try #require(tree[invocation].kind == .invoke)
        let ended = try #require(tree.children(invocation).last)
        var node = ended
        for (name, parameter, statements) in [("onEnded", "finished", 2), ("onChanged", "sample", 3)] {
            try #require(tree[node].kind == .builder)
            #expect(tree.text(node) == parameter)
            let callee = try #require(tree.children(node).first)
            #expect(tree[callee].kind == .member)
            #expect(tree.text(callee) == name)
            let body = try #require(tree.children(node).last)
            try #require(tree[body].kind == .block)
            #expect(tree.children(body).count == statements)
            node = try #require(tree.children(callee).first)
        }
        #expect(tree.text(node) == "DragGesture")
    }
}

@Test func rejectMalformedClosureParameters() throws {
    let parser = LiveViewParser(snapshot: true)
    for spelling in ["in", "sample, other in", "sample inout", "let in", "sample: Value in"] {
        let source = translationProbe.replacingOccurrences(of: "sample in", with: spelling)
        #expect(throws: CompilerDiagnostic.self) {
            try parser.parse(SourceFile(name: "Translation.swift", source: source))
        }
    }
}

// A leading identifier can be the first statement of a parameterless
// closure. The immediately following token must be the keyword 'in'.
@Test func unnamedMemberClosureKeepsFirstStatement() throws {
    let source = translationProbe.replacingOccurrences(of: "finished in", with: "input()")
    let tree = try LiveViewParser(snapshot: true).parse(SourceFile(name: "Input.swift", source: source))
    let root = try #require(tree.liveView?.body)
    let invocation = try #require(tree.children(root).first)
    let ended = try #require(tree.children(invocation).last)
    #expect(tree.text(ended).isEmpty)
    let block = try #require(tree.children(ended).last)
    let first = try #require(tree.children(block).first)
    #expect(tree[first].kind == .call)
    #expect(tree.text(first) == "input")
}

@Test func namedCallbacksNeverCompileAsInertViews() throws {
    let compiler = Compiler.snapshotView()
    let beforeGesture = try #require(translationProbe.range(of: ".gesture(")?.lowerBound)
    let prefix = String(translationProbe[..<beforeGesture])
    let suffix = "\n    }\n}"
    let cases = [
        (translationProbe, "onChanged"),
        (prefix + ".gesture(DragGesture().onEnded { event in count += 1 })" + suffix, "onEnded"),
        (prefix + ".gesture(DragGesture().onChanged { event in count += 1 })" + suffix, "onChanged"),
        (prefix + ".onTapGesture { location in count += 1 }" + suffix, "onTapGesture"),
        (prefix + ".onChange(of: count) { next in count = next }" + suffix, "onChange"),
        (prefix + ".custom { item in count += 1 }" + suffix, "custom")
    ]
    for (source, name) in cases {
        let start = try #require(source.range(of: "." + name)?.lowerBound)
        let offset = source[..<start].utf8.count + 1
        do {
            _ = try compiler.compile(source)
            Issue.record("silently accepted .\(name)")
        } catch let diagnostic as CompilerDiagnostic {
            #expect(diagnostic.offset == offset)
            #expect(diagnostic.message == "unsupported named callback '.\(name)' in view builder")
        }
    }
    // A subsequent valid edit continues to compile on the same compiler.
    #expect(try !compiler.compile(prefix + suffix).isEmpty)
}

@Test func unnamedCallbacksNeverCompileAsInertViews() throws {
    let compiler = Compiler.snapshotView()
    let beforeGesture = try #require(translationProbe.range(of: ".gesture(")?.lowerBound)
    let prefix = String(translationProbe[..<beforeGesture])
    let suffix = "\n    }\n}"
    for modifier in [
        ".onTapGesture { count += 1 }",
        ".gesture(DragGesture(minimumDistance: 6).onChanged { offset = $0.translation })",
        ".onAppear { count += 1 }"
    ] {
        do {
            _ = try compiler.compile(prefix + modifier + suffix)
            Issue.record("silently accepted \(modifier)")
        } catch let diagnostic as CompilerDiagnostic {
            // At the modifier name, or the enclosing gesture for the shorthand argument.
            #expect(diagnostic.offset == prefix.utf8.count + 1)
        }
    }
    #expect(try !compiler.compile(prefix + suffix).isEmpty)
}
