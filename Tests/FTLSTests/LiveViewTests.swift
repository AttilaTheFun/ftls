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
