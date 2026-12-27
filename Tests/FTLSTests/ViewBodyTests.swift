import Foundation
import FTLS
import Testing

private let views = #"""
    import SwiftUI
    struct Title: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("A short title").font(.title)
                HStack {
                    Text("The 16th byte: ✨").fontWeight(.heavy)
                    Text(verbatim: "More than one chunk").bold().italic().monospaced()
                }
                Text("Caption").font(.system(size: 16, design: .rounded)).kerning(3)
            }
            .tracking(-1)
        }
    }
    struct Footer: View {
        var body: some View { Text("**Done**") }
    }
    """#

@Test func nativeViewBuilders() async throws {
    for platform in [ARM64Platform.linux, .macOS] {
        let compiler = Compiler.staticViews(module: "Example", platform: platform)
        let input = SourceFile(name: "Views.swift", source: views)
        let target = Target.arm64(platform)
        var session = compiler.makeSession()
        session.update(input)
        let baseline = try session.compile(to: target)
        let parallel = try await compiler.compileConcurrently(sources: [input], to: target)
        #expect(parallel.bytes == baseline.bytes)
        #expect(session.moduleInterface?.exports.map(\.name) == ["ftlsBodyTitle", "ftlsBodyFooter"])
        let changed = SourceFile(name: input.name, source: views.replacingOccurrences(of: "**Done**", with: "Finish"))
        session.update(changed)
        let edit = try session.compile(to: target)
        #expect(edit.metrics.functionsReused == 1)
        #expect(edit.bytes != baseline.bytes)
        #expect(try compiler.compile(sources: [changed], to: target).bytes == edit.bytes)
        #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(views, to: target) }
    }
}

@Test(arguments: [
    #"Text(input)"#, #"Text("hi").font(.notAStyle)"#, #"Text("hi").bold(true)"#,
    #"VStack { Button("Tap") {} }"#, #"VStack { }"#, #"VStack(alignment: .top) { Text("bad") }"#,
    #"HStack(spacing: 3, spacing: 1) { Text("bad") }"#, #"Text("hi \(world)")"#,
    #"Text("hi").font(.system(weight: .bold))"#, #"Text("A"); Text("B")"#,
])
func invalidView(_ body: String) {
    let compiler = Compiler.staticViews(module: "Example", platform: .linux)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile("import SwiftUI\nstruct Page: View { var body: some View { \(body) } }", to: .arm64(.linux))
    }
}
