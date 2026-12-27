import Foundation
import FTLS
import Testing

private let views = #"""
    import SwiftUI
    struct Title: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Try \(Text("nested \(Image(systemName: "star"))").bold()) here")
                    .underline(color: .red).strikethrough().foregroundStyle(.orange)
                Text("Fitted").monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).frame(width: 220, alignment: .leading)
                Text("Font").font(.custom("Karla", fixedSize: 17).bold()).fixedSize(horizontal: false, vertical: true)
                Label("Folders", systemImage: "folder").labelStyle(.iconOnly).font(.title2)
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.25)).frame(width: 50, height: 50)
                    Circle().fill(Color.green).padding(6)
                }
                Grid(alignment: .leading, horizontalSpacing: 4, verticalSpacing: 7) {
                    GridRow { Text("A"); Text("B") }
                    GridRow { Rectangle().fill(Color.blue); Ellipse().fill(Color.pink) }
                }
                Divider()
                HStack {
                    Spacer()
                    Text("Priority").layoutPriority(1)
                }
                .frame(width: 160, height: 44).background(Color.green.opacity(0.2))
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
        private let value = "**Done**"
        var body: some View {
            Text(value).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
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
        #expect(try session.declarationNames() == [["ftlsBodyTitle", "ftlsBodyFooter"]])
        let parallel = try await compiler.compileConcurrently(sources: [input], to: target)
        #expect(parallel.bytes == baseline.bytes)
        #expect(session.moduleInterface?.exports.map(\.name) == ["ftlsBodyTitle", "ftlsBodyFooter"])
        let changed = SourceFile(name: input.name, source: views.replacingOccurrences(of: "**Done**", with: "Finish"))
        session.update(changed)
        #expect(throws: CompilerDiagnostic.self) { try session.declarationNames() }
        let edit = try session.compile(to: target)
        #expect(edit.metrics.functionsReused == 1)
        #expect(edit.bytes != baseline.bytes)
        #expect(try compiler.compile(sources: [changed], to: target).bytes == edit.bytes)
        #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(views, to: target) }
    }
}

@Test(arguments: [
    #"Text("x").background(Other.green.opacity(0.4))"#, #"Spacer(minLength: 4)"#,
    #"Text("x").frame(height: 1, width: 2)"#, #"Divider(3)"#,
    #"Label("X", image: "x")"#, #"Label("X", systemImage: "x").labelStyle(.wrong)"#,
    #"Text("x").lineLimit(1.5)"#, #"Text("x").lineLimit(1).kerning(1)"#,
    #"Text("x").font(.custom("Karla", scale: 4))"#, #"Text("x").frame(width: 1, alignment: .top)"#,
    #"Text("x").frame(maxWidth: .greatestFiniteMagnitude)"#, #"Text("x").truncationMode(.end)"#,
    #"Text("bad \(Text("title").frame(width: 4))")"#, #"Text("bad").foregroundColor(.unknown)"#,
    #"Text(input)"#, #"Text("hi").font(.notAStyle)"#, #"Text("hi").bold(true)"#,
    #"ZStack(spacing: 5) { Text("bad") }"#, #"GridRow { Text("bad") }"#,
    #"Grid { VStack { Text("bad") } }"#, #"Grid { Text("bad") }"#,
    #"Grid(verticalSpacing: 4, horizontalSpacing: 6) { GridRow { Text("bad") } }"#,
    #"Rectangle(cornerRadius: 3).fill(Color.red)"#, #"RoundedRectangle().fill(Color.green)"#,
    #"Circle().fill(Color.unknown)"#, #"Circle().fill(Color.purple.opacity(bad: 0.5))"#,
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

@Test func projectedStateEdits() throws {
    let source = #"""
        import SwiftUI
        struct Flags: View {
            @State private var first: Bool = true
            @State private var second = false
            var body: some View {
                VStack {
                    Toggle("One", isOn: $first)
                    Toggle(isOn: $second) { Label("Two", systemImage: "star") }.disabled(false)
                    Text("\(second ? "yes" : "no")")
                }
            }
        }
        struct Other: View { var body: some View { Text("Other") } }
        """#
    for platform in [ARM64Platform.linux, .macOS] {
        let target = Target.arm64(platform)
        let compiler = Compiler.staticViews(module: "FlagsApp", platform: platform)
        var session = compiler.makeSession()
        session.update(SourceFile(name: "View.swift", source: source))
        let first = try session.compile(to: target)
        let changed = source.replacingOccurrences(of: "$first", with: "$second")
        let input = SourceFile(name: "View.swift", source: changed)
        session.update(input)
        let edit = try session.compile(to: target)
        #expect(edit.metrics.functionsReused == 1)
        #expect(edit.bytes != first.bytes)
        #expect(try compiler.compile(sources: [input], to: target).bytes == edit.bytes)
    }
}

@Test(arguments: [
    #"Toggle("One", isOn: $unknown)"#, #"Toggle("One", isOn: flag)"#,
    #"Toggle("One", isOn: $ flag)"#, #"Toggle("One", active: $flag)"#,
    #"Toggle(isOn: $flag) { Text("a"); Text("b") }"#,
    #"Toggle("One", isOn: $flag).disabled(flag)"#,
    #"Text("\(unknown ? "y" : "n")")"#, #"Text("\(flag ? 1 : 2)")"#,
    #"Grid { Toggle(isOn: $flag) { Text("x") } }"#,
])
func invalidBinding(_ body: String) {
    let compiler = Compiler.staticViews(module: "Test", platform: .linux)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile("""
            import SwiftUI
            struct Page: View {
                @State private var flag = true
                var body: some View { \(body) }
            }
            """, to: .arm64(.linux))
    }
}

@Test(arguments: ["@State private var flag = 1", "@State private var flag: String = false",
                  "@State private var flag = true; private let flag = \"x\"",
                  "@State private var flag = true; @State private var flag = false",
                  "@Binding private var flag = false", "@State var flag = true"])
func invalidState(_ property: String) {
    let compiler = Compiler.staticViews(module: "Test", platform: .linux)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile("import SwiftUI\nstruct Page: View { \(property); var body: some View { Divider() } }",
                             to: .arm64(.linux))
    }
}
