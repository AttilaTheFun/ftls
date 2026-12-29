import Foundation
import FTLS
import Testing

private let screen = #"""
    import SwiftUI
    import Observation
    @main
    struct TapApp: App {
        var body: some Scene { WindowGroup { NavigationStack { Taps() } } }
    }
    struct Taps: View {
        @State private var score: Int = 2
        var body: some View {
            VStack(spacing: 4) {
                Text("Score \(score)").font(.title2).foregroundColor(.secondary)
                Button("Add") { score += 2 }.buttonStyle(.borderedProminent)
                Button("Double") { score = score * 2 }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Tap")
        }
    }
    """#

@Test func liveScreenEdits() throws {
    let compiler = Compiler.liveView(configuration: .init(wasmFuel: 100))
    var session = compiler.makeSession()
    var previous: [UInt8]?
    for source in [screen, screen.replacingOccurrences(of: "score += 2", with: "score -= 4"),
                   screen.replacingOccurrences(of: "score", with: "total"), screen] {
        session.update(SourceFile(name: "App.swift", source: source))
        let artifact = try session.compile()
        #expect(artifact.metrics.functions == 3)
        #expect(artifact.bytes == (try compiler.compile(source)))
        #expect(previous != artifact.bytes)
        previous = artifact.bytes
    }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(screen, to: .arm64(.linux)) }
    #expect(throws: CompilerDiagnostic.self) { try Compiler().compile(screen) }
}

@Test func liveScreenRefusals() throws {
    let compiler = Compiler.liveView()
    for (from, to) in [
        ("Taps()", "Other()"), ("Int = 2", "Bool = false"), ("Int = 2", "Int = 2147483648"),
        ("score += 2", "other += 2"), ("score += 2", "score += missing"),
        ("score += 2", "score += 1.5"), ("score += 2", "score += 1; score -= 1"),
        ("score += 2", "score = ftls_action1_1(0)"), ("\\(score)", "\\(unknown)"),
        ("Text(", "Label("), ("Text(", "Slider("), (".padding()", ".padding(10)"),
        (".infinity", ".nan"), ("import Observation", "import Unknown"),
        (".borderedProminent", ".unknown"), ("WindowGroup", "Settings")
    ] {
        let invalid = screen.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") { try compiler.compile(invalid) }
    }
}

@Test func standaloneLiveScreen() throws {
    let source = #"""
        import SwiftUI
        struct StepperScreen: View {
            @State private var value = 0
            var body: some View {
                HStack {
                    Text("\(value)")
                    Button("Next") { value += 1 }
                }
            }
        }
        """#
    let artifact = try Compiler.liveView().compile(sources: [.init(name: "Stepper.swift", source: source)])
    #expect(artifact.metrics.functions == 2)
}

private let pair = screen
    .replacingOccurrences(of: "score: Int = 2", with: "score: Int = 2\n    @State private var ready: Bool = false")
    .replacingOccurrences(of: "score = score * 2", with: "ready = !ready")

@Test func sharedScreenEdits() throws {
    let compiler = Compiler.sharedView(configuration: .init(wasmFuel: 1, wasmFuelPerCall: true))
    var session = compiler.makeSession()
    var last: [UInt8]?
    for source in [screen, pair, pair.replacingOccurrences(of: "false", with: "true"),
                   pair.replacingOccurrences(of: "ready = !ready", with: "ready = true"), screen] {
        session.update(SourceFile(name: "App.swift", source: source))
        let result = try session.compile()
        #expect(result.metrics.functions == 3)
        #expect(result.bytes == (try compiler.compile(source)))
        #expect(result.bytes != last)
        #expect(result.bytes.contains(Array("FTV2".utf8)))
        #expect(!result.bytes.contains(Array("ftls_view1_".utf8)))
        last = result.bytes
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler.liveView().compile(pair) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(pair, to: .arm64(.linux)) }
}

@Test func sharedScreenBounds() throws {
    let compiler = Compiler.sharedView()
    let many = (0..<31).map { "@State private var n\($0) = 0\n" }.joined()
    let limit = pair.replacingOccurrences(of: "var body: some View", with: many + "var body: some View")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(limit) }
    _ = try compiler.compile(limit.replacingOccurrences(of: "@State private var n30 = 0\n", with: ""))
    for (from, to) in [
        ("ready", "score"), ("ready", String(repeating: "x", count: 129)),
        ("Bool = false", "Bool = 0"), ("Int = 2", "Int = true"),
        ("ready = !ready", "ready = 1"), ("ready = !ready", "ready = score == 2"),
        ("score += 2", "score = ready"), ("score += 2", "score = ftls_action2_0(1)"),
        ("score += 2", "score = 0; ready = false"),
        ("Text(", String(repeating: "Text(\"x\")\n", count: 1024) + "Text("),
        ("Text(", String(repeating: "Text(\"\(String(repeating: "w", count: 32768))\")\n", count: 2) + "Text(")
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(pair.replacingOccurrences(of: from, with: to)) }
    }
}

// A v2 plan has no branch records. A branch in the native instruction
// stream alone would leave both string literals in the exported plan.
@Test func sharedV2RejectsConditionalInterpolation() throws {
    let source = #"""
        import SwiftUI
        struct Flag: View {
            @State private var ready = false
            var body: some View {
                Text("\(ready ? "a" : "b")")
            }
        }
        """#
    do {
        _ = try Compiler.sharedView().compile(source)
        Issue.record("v2 accepted a conditional interpolation without a branch operation")
    } catch let error as CompilerDiagnostic {
        #expect(String(describing: error).contains("expected an @State Bool condition"))
    }
}
