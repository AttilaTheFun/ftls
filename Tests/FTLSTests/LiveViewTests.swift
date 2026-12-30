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

private let probe = #"""
    import SwiftUI
    import Isomer
    import Observation
    @main
    struct SampleApp: App {
        var body: some Scene { WindowGroup { NavigationStack { Probe() }.preferredColorScheme(.light) } }
    }
    struct Probe: View {
        @State private var count = 0
        @State private var ready = false
        var body: some View {
            VStack(spacing: 8) {
                Text("Score \(count)")
                if ready {
                    Text(verbatim: "Done")
                } else {
                    Text(verbatim: "Wait")
                }
                Button("Next") { count += 1; ready = !ready }
            }
        }
    }
    """#

@Test func liveAppDeclarationOrder() throws {
    for (compiler, source) in [(Compiler.liveView(), screen), (Compiler.sharedView(), screen),
                               (Compiler.snapshotView(), probe)] {
        let start = try #require(source.range(of: "@main")?.lowerBound)
        let end = try #require(source.range(of: "struct Taps: View")?.lowerBound
            ?? source.range(of: "struct Probe: View")?.lowerBound)
        let app = String(source[start..<end])
        let view = String(source[..<start]) + source[end...]
        let trailing = view + "\n" + app
        let leading = try compiler.compile(source)
        #expect(try compiler.compile(trailing) == leading)
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source + "\n" + app) }
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(trailing + app) }
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(trailing.replacingOccurrences(of: "WindowGroup", with: "Settings"))
        }
    }
}

@Test func snapshotAppNameConflicts() throws {
    let compiler = Compiler.snapshotView()
    let app = "@main struct BoardApp: App { var body: some Scene { WindowGroup { Board() } } }"
    let leading = board.replacingOccurrences(of: "enum Direction", with: app + "\nenum Direction")
    let trailing = board + "\n" + app
    #expect(try compiler.compile(leading) == compiler.compile(trailing))
    for name in ["Board", "Tile", "Direction"] {
        for source in [leading, trailing] {
            #expect(throws: CompilerDiagnostic.self) {
                try compiler.compile(source.replacingOccurrences(of: "BoardApp", with: name))
            }
        }
    }
}

@Test func snapshotTrailingWindowGroup() throws {
    let compiler = Compiler.snapshotView()
    let imports = "import SwiftUI\n"
    let app = "@main struct CounterApp: App { var body: some Scene { WindowGroup { CounterScreen() } } }"
    let view = """
        struct CounterScreen: View {
            @State private var count = 0
            var body: some View { Button("Tap me") { count += 1 } }
        }
        """
    let source = imports + view + "\n" + app
    let expected = try compiler.compile(imports + app + "\n" + view)
    var session = compiler.makeSession()
    session.update(SourceFile(name: "Counter.swift", source: source))
    #expect(try session.compile().bytes == expected)
    for invalid in [
        app.replacingOccurrences(of: "CounterScreen()", with: "Other()"),
        app.replacingOccurrences(of: "CounterApp", with: "CounterScreen"),
        app.replacingOccurrences(of: "CounterScreen()", with: "CounterScreen(count: 1)"),
        app + "\nstruct Extra {}"
    ] {
        session.update(SourceFile(name: "Counter.swift", source: imports + view + "\n" + invalid))
        #expect(throws: CompilerDiagnostic.self) { try session.compile() }
        session.update(SourceFile(name: "Counter.swift", source: source))
        #expect(try session.compile().bytes == expected)
    }
}

@Test func snapshotActionMethods() throws {
    let compiler = Compiler.snapshotView()
    func screen(_ calls: String, _ methods: String) -> String {
        probe.replacingOccurrences(of: "count += 1; ready = !ready", with: calls)
            .replacingOccurrences(of: "var body: some View {", with: "\(methods)\nvar body: some View {")
    }
    let direct = try compiler.compile(probe)
    let nested = """
        private func advance() { bump(); flip() }
        private func flip() -> Void { ready = !ready }
        private func bump() { count += 1 }
        """
    #expect(try compiler.compile(screen("advance()", nested)) == direct)
    let twice = probe.replacingOccurrences(of: "Button(\"Next\")", with:
        "Button(\"First\") { count += 1; ready = !ready }\nButton(\"Next\")")
    let shared = screen("advance()", nested).replacingOccurrences(of: "Button(\"Next\")", with:
        "Button(\"First\") { advance() }\nButton(\"Next\")")
    #expect(try compiler.compile(shared) == compiler.compile(twice))
    for (calls, methods, message) in [
        ("advance(1)", nested, "without arguments"),
        ("advance(); count = ready", nested, "scalar expression"),
        ("advance()", "private func advance() { advance() }", "recursive action"),
        ("advance()", "private func advance() { b() }\nprivate func b() { advance() }", "recursive action"),
        ("advance()", "private func advance() { missing() }", "expected one assignment"),
        ("advance()", "private func advance() { count = ready }", "scalar expression"),
        ("advance()", "private func advance() {}", "number of state updates"),
        ("advance(1)", "private func advance(_ n: Int) { count += n }", "parameters are unsupported"),
        ("count += 1", nested, "unreferenced view helper")
    ] {
        do {
            _ = try compiler.compile(screen(calls, methods))
            Issue.record("accepted \(calls) with \(methods)")
        } catch {
            #expect(String(describing: error).contains(message))
        }
    }
    func chain(_ count: Int) -> String {
        (0..<count).map { i in
            let body = i == count - 1 ? "count += 1; ready = !ready" : "step\(i+1)()"
            return "private func step\(i)() { \(body) }"
        }.joined(separator: "\n")
    }
    #expect(try compiler.compile(screen("step0()", chain(32))) == direct)
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(screen("step0()", chain(33))) }

    // Count expanded calls even if an empty body contributes no writes.
    let fanout = (1...9).reduce("private func f0() {}") { declarations, i in
        declarations + "\nprivate func f\(i)() { f\(i-1)(); f\(i-1)() }"
    }
    let inline = "count += 1; ready = !ready"
    #expect(try compiler.compile(screen("f9(); f0(); " + inline, fanout)) == direct)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(screen("f9(); f0(); f0(); " + inline, fanout))
    }
    let duringRender = screen("advance()", nested)
        .replacingOccurrences(of: "if ready {", with: "advance()\nif ready {")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(duringRender) }
}

@Test func sequentialScalarWrites() throws {
    let compiler = Compiler.snapshotView()
    func source(_ actions: String) -> String {
        probe.replacingOccurrences(of: "count += 1; ready = !ready", with: actions)
    }
    let nested = source("reset(); step(); step()").replacingOccurrences(of: "var body: some View {", with: """
        private func reset() { count = 0; ready = false }
        private func step() { count += 1; ready = !ready }
        var body: some View {
        """)
    let flat = source("count = 0; ready = false; count += 1; ready = !ready; count += 1; ready = !ready")
    #expect(try compiler.compile(nested) == compiler.compile(flat))
    let limit = Array(repeating: "count += 1", count: 128).joined(separator: "; ")
    _ = try compiler.compile(source(limit))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source(limit + "; count += 1")) }
}

@Test func snapshotEdits() throws {
    let compiler = Compiler.snapshotView()
    var session = compiler.makeSession()
    let changed = probe.replacingOccurrences(of: "if ready", with: "if !ready")
    for source in [probe, changed, pair, screen, probe] {
        session.update(SourceFile(name: "Screen.swift", source: source))
        let result = try session.compile()
        #expect(result.bytes == (try compiler.compile(source)))
        #expect(result.bytes.contains(Array("FTS3".utf8)))
        #expect(result.bytes.contains(Array("ftls_plan3".utf8)))
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(probe) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(probe, to: .arm64(.linux)) }
    for (from, to) in [("if ready", "if count"), ("if ready", "if missing"),
                       ("ready = !ready", "count -= false"), ("ready = !ready", "ready = count > 1"),
                       ("ready = !ready", "ready = 1"), (".light", ".other"),
                       ("spacing: 8", "spacing: 65537")] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(probe.replacingOccurrences(of: from, with: to))
        }
    }
}

@Test func snapshotLimitsAndLayout() throws {
    let compiler = Compiler.snapshotView()
    let view = probe.replacingOccurrences(of: "VStack(spacing: 8)", with: "ZStack(alignment: .topLeading)")
        .replacingOccurrences(of: "Text(verbatim: \"Done\")", with: #"""
            Text("\(ready ? "a" : "b")")
                .foregroundColor(Color(red: 0.1, green: 0.2, blue: 0.3))
                .padding(.horizontal, 20)
                .frame(width: 200, height: 100, alignment: .top)
            """#)
    _ = try compiler.compile(view)
    for (from, to) in [
        ("red: 0.1", "red: 1.1"), ("width: 200", "width: -1"),
        (".horizontal", ".invalid"), ("ready ?", "count ?"),
        ("\"a\" : \"b\"", "\"a\" : count"), ("alignment: .top)", "alignment: .other)"),
        ("Text(\"Score", String(repeating: "Text(\"\(String(repeating: "w", count: 25000))\")\n", count: 2) + "Text(\"Score")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to.prefix(40))") {
            try compiler.compile(view.replacingOccurrences(of: from, with: to))
        }
    }
}

private let swatches = """
    import SwiftUI
    import Isomer
    import Observation
    struct Swatches: View {
        @State private var ready = false
        private let boardColor = Color(red: 0.73, green: 0.67, blue: 0.60)
        private let ink: Color = Color(red: 0.11, green: 0.10, blue: 0.13, opacity: 0.5)
        var body: some View {
            VStack {
                Rectangle().fill(ink).frame(height: 1)
                RoundedRectangle(cornerRadius: 10).fill(boardColor)
                Circle().fill(Color.white.opacity(0.78))
                Capsule().fill(ink.opacity(0.5))
                Ellipse().fill(Color.black)
                if ready { Text("On").background(boardColor) }
                Button("Toggle") { ready = !ready }
            }.background(Color.white)
        }
    }
    """

@Test func snapshotShapes() throws {
    let compiler = Compiler.snapshotView()
    _ = try compiler.compile(swatches)
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(swatches) }
    for (from, to) in [
        ("Rectangle().fill(ink)", "Rectangle()"),
        ("Rectangle().fill(ink)", "Rectangle().fill(ink).fill(ink)"),
        ("Rectangle().fill(ink)", "Text(\"Hi\").fill(ink)"),
        ("Rectangle().fill(ink)", "Rectangle(cornerRadius: 2).fill(ink)"),
        ("Circle()", "Circle(cornerRadius: 1)"), ("cornerRadius: 10", "cornerRadius: -1"),
        ("cornerRadius: 10", "cornerRadius: 65537"), ("cornerRadius: 10", "style: 1"),
        ("red: 0.73", "red: -1"), ("opacity: 0.5", "opacity: 1.1"),
        ("opacity(0.78)", "opacity(1.2)"), ("background(Color.white)", "background(ready)"),
        ("private let ink", "private let ready"), ("private let ink", "private let boardColor"),
        ("fill(ink)", "fill(missing)"), ("fill(ink)", "fill(Color.primary)")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(swatches.replacingOccurrences(of: from, with: to))
        }
    }
}

@Test func snapshotViewExtensions() throws {
    let declaration = """
        extension View {
            @ViewBuilder func compactTitle() -> some View {
                if #available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *) {
                    toolbarTitleDisplayMode(.inline)
                } else { self }
            }
            @ViewBuilder func anchor() -> some View { self.defaultScrollAnchor(.bottomTrailing) }
        }
        """
    let compiler = Compiler.snapshotView()
    let unused = screen + "\n" + declaration
    #expect(try compiler.compile(screen) == compiler.compile(unused))
    let source = unused.replacingOccurrences(of: ".padding()", with: ".compactTitle().anchor()")
    let direct = screen.replacingOccurrences(of: ".padding()", with:
        ".toolbarTitleDisplayMode(.inline).defaultScrollAnchor(.bottomTrailing)")
    #expect(try compiler.compile(source) == compiler.compile(direct))
    for (from, to) in [
        ("compactTitle", "padding"), ("compactTitle", "anchor"), (".compactTitle()", ".compactTitle(1)"),
        (".inline", ".unknown"), ("bottomTrailing", "right"), ("extension View", "extension Other"),
        ("17.0", "1e2"), ("macOS", "iOS"), ("iOS", "Linux"), (", *", ""),
        ("else { self }", "else { Text(\"other\") }"), ("else { self }", ""),
        ("self.defaultScrollAnchor(.bottomTrailing)", "self.anchor()")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
}

private let board = #"""
    import SwiftUI
    import Isomer
    import Observation

    enum Direction { case up, down, left, right }

    struct Tile: Identifiable {
        let id: Int
        var row: Int
        var col: Int
        var value: Int
        var merging = false
        var entering: Direction? = nil
    }

    struct Board: View {
        @State private var tiles: [Tile] = []
        var body: some View {
            VStack {
                ForEach(tiles) { tile in
                    HStack {
                        Text("Tile \(tile.id)")
                        if tile.merging { Text("Merging") }
                        Text("Value \(tile.value)")
                    }
                }
            }
        }
    }
    """#

private let lookupSource = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct Tile: Identifiable {
        let id: Int
        var row: Int
        var col: Int
        var value: Int
        var merging = false
    }

    struct Lookup: View {
        @State private var tiles: [Tile] = []
        @State private var selected = 0
        var body: some View {
            VStack {
                Text("Value \(value(at: selected, 2))")
                if tiles.contains(where: { $0.value >= 2048 }) {
                    Text("Won")
                }
                ForEach(tiles) { tile in Text("Tile \(tile.value)") }
                Text("Origin \(value(at: 0, 0))")
            }
        }

        private func value(at row: Int, _ col: Int) -> Int {
            tiles.first { !$0.merging && $0.row == row && $0.col == col }?.value ?? 0
        }
    }
    """#

@Test func snapshotSearchAcrossNestedArms() throws {
    let source = lookupSource
        .replacingOccurrences(of: "var selected = 0", with: "var expanded = false")
        .replacingOccurrences(of: #"Text("Value \(value(at: selected, 2))")"#, with: "if expanded {")
        .replacingOccurrences(of: #"Text("Won")"#, with: #"Text("Won \(value(at: 1, 2))")"#)
        .replacingOccurrences(of: #"ForEach(tiles) { tile in Text("Tile \(tile.value)") }"#,
                              with: #"} else { Text("Hidden") }"#)
    // The origin lookup follows the outer conditional and always runs.
    let bytes = try Compiler.snapshotView(configuration: .init(wasmFuel: 8)).compile(source)
    #expect(bytes.contains(Array("FTS3".utf8) + [2, 0]))
}

@Test func snapshotRowSearches() throws {
    let compiler = Compiler.snapshotView(configuration: .init(wasmFuel: 512))
    let test = "$0.value >= 2048"
    let query = "tiles.first { !$0.merging && $0.row == row && $0.col == col }?.value ?? 0"
    _ = try compiler.compile(lookupSource)
    for (from, to) in [
        (test, "t in t.merging || t.value <= -2"),
        (query, "tiles.first(where: { t in t.id == row })?.value ?? -2147483648")
    ] {
        _ = try compiler.compile(lookupSource.replacingOccurrences(of: from, with: to))
    }
    for (from, to) in [
        (test, "$0.merging > 0"), (test, "$0.missing == 1"), (test, "true"),
        (test, "t in $0.value > 0"), (test, "$0.id"), (test, "$0.value == unknown"),
        (test, "t in t.value > t"), (test, "t in t.value > 0 && missing()"),
        (query, "tiles.first { $0.merging }?.merging ?? 0"),
        (query, "tiles.first { $0.merging }!.value"),
        (query, "tiles.first { $0.merging }?.value ?? row"),
        (query, "tiles.first { $0.merging }?.value ?? 2147483648"),
        (query, "tiles.filter { $0.merging }.first?.value ?? 0"),
        (query, "1"), ("value(at: selected, 2)", "value(selected, 2)"),
        (#"Text("Tile \(tile.value)")"#, #"Text("\(value(at: tile.row, 2))")"#)
    ] {
        let source = lookupSource.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self, "\(to)") { try compiler.compile(source) }
    }
}

@Test func snapshotTileEffects() throws {
    let compiler = Compiler.snapshotView()
    func tile(_ modifiers: String) -> String {
        board.replacingOccurrences(of: #"Text("Tile \(tile.id)")"#, with: #"Text("Tile")"# + modifiers)
    }
    for valid in [
        ".scaleEffect(0).opacity(1)", ".opacity(0).scaleEffect(16)",
        ".scaleEffect(tile.entering == nil ? 1 : 0.6).opacity(tile.entering == nil ? 1 : 0.4)",
        ".opacity(tile.entering != nil ? 0.25 : (tile.value < 4 ? 1 : 0.8))"
    ] {
        let bytes = try compiler.compile(tile(valid))
        #expect(bytes.contains(Array("FTS3".utf8) + [6, 0]))
    }
    for bad in [
        ".scaleEffect()", ".scaleEffect(x: 1, y: 2)", ".scaleEffect(1, anchor: .top)",
        ".opacity(value: 0)", ".opacity(1, 0)", ".scaleEffect(16.01)", ".opacity(1.01)",
        ".opacity(tile.entering < nil ? 0 : 1)", ".opacity(tile.entering == 0 ? 0 : 1)",
        ".opacity(tile.merging == nil ? 0 : 1)", ".scaleEffect(tile.value != nil ? 1 : 0)",
        ".scaleEffect(tile.entering == nil ? 17 : 1)", ".opacity(tile.entering != nil ? 0 : 1.1)"
    ] {
        #expect(throws: CompilerDiagnostic.self, "\(bad)") { try compiler.compile(tile(bad)) }
    }
    for value in ["-0.01", ".infinity", ".nan", "1e999", "tile.value", "false"] {
        for name in ["scaleEffect", "opacity"] {
            #expect(throws: CompilerDiagnostic.self, "\(name) \(value)") {
                try compiler.compile(tile(".\(name)(\(value))"))
            }
        }
    }
}

@Test func snapshotRecordArray() throws {
    let compiler = Compiler.snapshotView()
    _ = try compiler.compile(board)
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(board) }
    let bare = """
        import SwiftUI
        struct Number: Identifiable {
            var n: Int
            let id: Int
        }
        struct Numbers: View {
            @State private var flag = false
            @State private var list: [Number] = []
            var body: some View {
                VStack {
                    ForEach(list) { item in Text("first") }
                    ForEach(list) { other in Text("second") }
                    Button("Toggle") { flag = !flag }
                }
            }
        }
        """
    _ = try compiler.compile(bare)
    let many = Array(repeating: "Text(\"a\")", count: 1024).joined(separator: "\n")
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(bare.replacingOccurrences(of: "Text(\"first\")", with: many))
    }
    let large = String(repeating: "a", count: 25_000)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(bare.replacingOccurrences(of: "first", with: large)
            .replacingOccurrences(of: "second", with: large))
    }
    for (from, to) in [
        ("up, down", "up, up"), ("left", "left(Int)"), ("up, down", "up, " + (0..<32).map { "p\($0)" }.joined(separator: ", ")),
        ("let id: Int", "var id: Int"), ("let id: Int", "let id: Bool"), ("let id: Int", "let index: Int"),
        ("var col", "var row"), ("var value: Int", "var value: String"), ("Direction?", "Other?"),
        ("var value: Int", "var value: Int; var a: Int; var b: Int; var c: Int"),
        ("= []", "= [1]"), ("[Tile]", "[Int]"), ("= []", "= []; @State private var more: [Tile] = []"),
        ("tile.value", "tile.merging"), ("tile.value", "tile.entering"), ("tile.value", "tile.unknown"),
        ("tile.value", "tiles"), ("tile.merging", "tile.value"), ("tile.merging", "tile.entering"),
        ("ForEach(tiles)", "ForEach(more)"), ("tile in", "tiles in"), ("tile in", ""),
        ("HStack {", "ForEach(tiles) { item in"), ("HStack {", "HStack { Button(\"Tap\") { tiles = [] };"),
        ("ForEach(tiles)", "ForEach(tiles, id: 1)")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(board.replacingOccurrences(of: from, with: to))
        }
    }
    for change in ["Button(\"Toggle\") { list += [] }", "ForEach(list) { i in Button(\"Toggle\") { flag = !flag } }"] {
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(bare.replacingOccurrences(of: "Button(\"Toggle\") { flag = !flag }", with: change))
        }
    }
}

private let dragProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct DragProbe: View {
        @State private var taps = 0
        @State private var dragOffset = CGSize.zero
        @State private var visible = true
        var body: some View {
            VStack {
                if visible {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white)
                        .offset(x: dragOffset.width, y: dragOffset.height)
                }
                Text("Taps \(taps)").offset(x: dragOffset.height, y: -2.5)
                Button("Next") { taps += 1; visible = !visible }
            }
        }
    }
    """#

@Test func snapshotSizeState() throws {
    let compiler = Compiler.snapshotView()
    let expected = try compiler.compile(dragProbe)
    for spelling in ["dragOffset: CGSize = .zero", "dragOffset: CGSize = CGSize.zero"] {
        let annotated = dragProbe.replacingOccurrences(of: "dragOffset = CGSize.zero", with: spelling)
        #expect(try compiler.compile(annotated) == expected)
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(dragProbe) }
    _ = try compiler.compile(board.replacingOccurrences(of: "var body:", with:
        "@State private var distance = CGSize.zero\nvar body:")
        .replacingOccurrences(of: "Text(\"Merging\")", with:
            "Text(\"Merging\").offset(x: distance.width, y: distance.height)"))
    for (from, to) in [
        ("dragOffset = CGSize.zero", "dragOffset = .zero"),
        ("dragOffset = CGSize.zero", "dragOffset: Int = CGSize.zero"),
        ("CGSize.zero", "CGSize.zero()"), ("CGSize.zero", "CGSize.init()"),
        ("CGSize.zero", "CGSize.infinity"), ("CGSize.zero", "CGPoint.zero"),
        ("dragOffset.width", "taps.width"), ("dragOffset.width", "dragOffset.x"),
        ("dragOffset.width", "dragOffset"), ("dragOffset.width", "other.width"),
        ("if visible", "if dragOffset"), (#"\(taps)"#, #"\(dragOffset)"#),
        ("x: dragOffset.width, y:", "y: dragOffset.height, x:"), (", y: -2.5", ""),
        ("-2.5", "-65537"), ("-2.5", "65536.5"), ("-2.5", "1e999"),
        ("-2.5", ".nan"), ("-2.5", ".infinity"), ("-2.5", "-.infinity"),
        ("visible = !visible", "dragOffset = .infinity"), ("taps += 1", "dragOffset.width = 2")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(dragProbe.replacingOccurrences(of: from, with: to))
        }
    }
}

private let viewportProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct ViewportProbe: View {
        @State private var taps = 0
        var body: some View {
            GeometryReader { geometry in
                VStack {
                    Rectangle().fill(Color.white)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    Text("Taps \(taps)").offset(x: geometry.size.width, y: geometry.size.height)
                    Button("Next") { taps += 1 }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
        }
    }
    """#

@Test func snapshotViewport() throws {
    let compiler = Compiler.snapshotView()
    let expected = try compiler.compile(viewportProbe)
    let renamed = viewportProbe.replacingOccurrences(of: "geometry", with: "bounds")
    #expect(try compiler.compile(renamed) == expected)
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(viewportProbe) }
    for (from, to) in [
        ("geometry in", "in"), ("geometry in", "taps in"),
        ("geometry in", "geometry in Text(\"extra\");"),
        ("geometry in", "geometry in let width: Int = geometry.size.width;"),
        ("GeometryReader {", "GeometryReader() {"),
        ("VStack {", "GeometryReader { other in"),
        ("geometry.size.width", "other.size.width"),
        ("geometry.size.width", "geometry.width"),
        ("geometry.size.width", "geometry.size.x"),
        ("geometry.size.width", "geometry.size.width + true"),
        ("geometry.size.height", "geometry.safeAreaInsets.top"),
        ("width: geometry", "maxWidth: geometry"),
        ("taps += 1", "taps = geometry.size.width")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(viewportProbe.replacingOccurrences(of: from, with: to))
        }
    }
}

private let standings = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct ResultRow: Identifiable {
        let id: Int
        var points: Int
        var leader = false
    }

    struct Standings: View {
        @State private var round = 0
        @State private var results: [ResultRow] = []
        var body: some View {
            VStack {
                Text("Round \(round)")
                ForEach(results) { result in
                    HStack {
                        Text("Player \(result.id)")
                        if result.leader { Text("Leader") }
                        Text("\(result.points) pts")
                    }
                }
                Button("Start") {
                    results = [
                        ResultRow(id: 7, points: 21, leader: true),
                        ResultRow(id: 3, points: 15),
                        ResultRow(id: 9, points: 12)
                    ]
                    round = 1
                }
                Button("Final") {
                    round += 1
                    results = [
                        ResultRow(id: 9, points: 34, leader: true),
                        ResultRow(id: 7, points: 31)
                    ]
                }
                Button("Reset") { results = []; round = 0 }
            }
        }
    }
    """#

@Test func snapshotReplacements() throws {
    let compiler = Compiler.snapshotView()
    _ = try compiler.compile(standings)
    let first = "ResultRow(id: 7, points: 21, leader: true)"
    func refused(_ source: String, _ message: String, at needle: String? = nil) throws {
        do {
            _ = try compiler.compile(source)
            Issue.record("accepted \(message)")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains(message), "\(error)")
            if let needle {
                let start = try #require(source.range(of: needle)?.lowerBound)
                #expect(error.offset == source[..<start].utf8.count, "\(error)")
            }
        }
    }
    for (operation, name) in [
        ("results.append()", "append"), ("results.removeAll()", "removeAll"),
        ("results.removeAll { $0.leader }", "removeAll"),
        ("results = results.filter { $0.leader }", "filter"),
        ("results[0].points = 12", "field update '.points'"),
        ("results[0] += \(first)", "subscript update")
    ] {
        try refused(standings.replacingOccurrences(of: "results = []", with: operation), name)
    }
    for (edit, message) in [
        ("ResultRow(id: 7)", "expected argument 'points'"),
        ("ResultRow(points: 1, id: 7)", "expected argument 'id'"),
        ("ResultRow(id: 7, points: round)", "require literals"),
        ("ResultRow(id: 7, points: 1 + 2)", "expected Int literal"),
        ("ResultRow(id: 7, points: 1, leader: 1)", "expected Bool literal"),
        ("ResultRow(id: 7, points: 1, other: true)", "unexpected record argument"),
        ("Wrong(id: 7, points: 1)", "memberwise")
    ] {
        try refused(standings.replacingOccurrences(of: first, with: edit), message)
    }
    let second = "3, points: 15"
    try refused(standings.replacingOccurrences(of: second, with: "7, points: 15"),
                "duplicate record id", at: "7, points: 15")
    try refused(standings.replacingOccurrences(of: second, with: "2147483648, points: 15"),
                "out of range", at: "2147483648")
    let rows = (0...32).map { "ResultRow(id: \($0), points: 0)" }.joined(separator: ",")
    try refused(standings.replacingOccurrences(of: "results = []", with: "results = [\(rows)]"),
                "safe row count of 32")
    let tile = "Tile(id: -1, row: 1, col: 0, value: 4)"
    let other = "Tile(id: -2147483648, row: 1, col: 0, value: 8, entering: .up)"
    let sample = board.replacingOccurrences(of: "ForEach(tiles)", with:
        "Button(\"Set\") { tiles = [\(tile), \(other)] }\nForEach(tiles)")
    let explicit = sample.replacingOccurrences(of: "value: 4)", with: "value: 4, merging: false, entering: nil)")
    #expect(try compiler.compile(sample) == compiler.compile(explicit))
    try refused(sample.replacingOccurrences(of: ".up", with: ".invalid"), "enum case", at: "invalid")
}

@Test func independentRowEdits() throws {
    let compiler = Compiler.snapshotView()
    func edit(_ operation: String) -> String {
        standings.replacingOccurrences(of: "results = []; round = 0", with: operation)
    }
    let row = "ResultRow(id: round, points: -12, leader: true)"
    let append = "results.append(\(row))"
    for source in [append + "; round += 1", "results[round] = \(row)", "results[0] = \(row)",
                   "round += 1; " + append, "round -= 1; results[round] = \(row)",
                   "round += 1; " + append + "; round += 1",
                   "results = []; " + append + "; round += 1; " + append,
                   append + "; results[0] = \(row); results = []"] {
        let bytes = try compiler.compile(edit(source))
        #expect(bytes.contains(Array("FTS3".utf8) + [6,0]))
    }
    for (operation, message) in [
        ("round += 1; " + append + "; round = results", "scalar expression"),
        ("round += 1; results.append(ResultRow(id: round, points: 1, leader: round))", "state type"),
        (append + "; results[true] = \(row)", "Int literal"),
        ("results.append(row: \(row))", "memberwise"),
        ("results.append(contentsOf: [\(row)])", "memberwise"),
        ("results.append(ResultRow(id: round, points: 1, leader: round))", "state type"),
        ("results.append(ResultRow(id: round, points: unknown))", "stored state"),
        ("results[true] = \(row)", "Int literal"),
        ("results[round + 1] = \(row)", "Int literal"),
        ("results[results] = \(row)", "state type"),
        ("results[-1] = Other(id: 1)", "memberwise")
    ] {
        do {
            _ = try compiler.compile(edit(operation))
            Issue.record("accepted \(operation)")
        } catch let error as CompilerDiagnostic {
            #expect(error.message.contains(message), "\(operation) gave \(error)")
        }
    }
}

private let axisProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct AxisProbe: View {
        @State private var axis: Bool? = nil
        @State private var count = 0
        var body: some View {
            VStack {
                if axis == nil { Text("Unlocked") }
                if axis != nil { Text("Locked") }
                if axis ?? false { Text("Horizontal") }
                if axis ?? true { Text("Default horizontal") }
                Text("Taps \(count)")
                Button("Horizontal") { axis = true; count += 1 }
                Button("Vertical") { count += 1; axis = false }
                Button("Release") { axis = nil }
            }
        }
    }
    """#

@Test func snapshotOptionalBool() throws {
    let compiler = Compiler.snapshotView()
    let empty = try compiler.compile(axisProbe)
    let locked = try compiler.compile(axisProbe.replacingOccurrences(of: "Bool? = nil", with: "Bool? = false"))
    let horizontal = try compiler.compile(axisProbe.replacingOccurrences(of: "Bool? = nil", with: "Bool? = true"))
    #expect(empty != locked && empty != horizontal && horizontal != locked)
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(axisProbe) }
    _ = try compiler.compile(axisProbe.replacingOccurrences(of: "axis == nil", with: "!(axis != nil)"))
    for (from,to) in [
        ("Bool? = nil","Bool? = 0"), ("Bool? = nil","Bool = nil"),
        ("Bool? = nil","Bool?? = nil"), ("Bool? = nil","Int? = nil"),
        ("axis == nil","axis"), ("axis != nil","count != nil"),
        ("axis ?? true","axis ?? count"), ("axis ?? false","axis ?? nil"),
        ("axis ?? true","axis ?? 0"), ("axis ?? true","axis && true"),
        ("axis = true","axis = 1"), ("axis = true","axis = !axis"),
        ("axis = nil","axis += 1"), ("axis = nil","axis = false; axis = nil"),
        (#"\(count)"#, #"\(axis)"#)
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(axisProbe.replacingOccurrences(of: from, with: to))
        }
    }
}

private let gestureProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    enum Heading { case up, down, left, right }

    struct GestureProbe: View {
        @State private var step: Heading? = nil
        @State private var keys: Set<Int> = []
        @State private var offset = CGSize.zero
        @State private var taps = 0
        var body: some View {
            VStack {
                if step == .left { Text("Left") }
                if step != nil { Text("Moving") }
                if keys.contains(-7) { Text("Selected") }
                if !keys.contains(0) { Text("No origin") }
                Text("Taps \(taps)").offset(x: offset.width, y: offset.height)
                Button("Start") {
                    step = .left
                    keys = [5, -9, 0]
                    offset = CGSize(width: -2.75, height: 4.5)
                    taps += 1
                }
                Button("Insert") { keys.insert(-7) }
                Button("Clear") { keys = []; step = nil; offset = .zero }
                Button("More") { offset = .zero; keys.insert(42); taps += 1 }
            }
        }
    }
    """#

@Test func snapshotBoundedState() throws {
    let compiler = Compiler.snapshotView()
    let original = try compiler.compile(gestureProbe)
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(gestureProbe) }
    let initial = try compiler.compile(gestureProbe.replacingOccurrences(of: "Heading? = nil", with: "Heading? = .right"))
    #expect(original != initial)
    let literal = try compiler.compile(gestureProbe.replacingOccurrences(of: "[5, -9, 0]", with: "[0, -9, -9, 5]"))
    #expect(original == literal)
    _ = try compiler.compile(gestureProbe.replacingOccurrences(of: "[5, -9, 0]", with: "[-2147483648, 2147483647]"))
    _ = try compiler.compile(gestureProbe.replacingOccurrences(of: "offset = .zero", with: "offset = CGSize.zero"))
    let full = "[" + (0..<32).map(String.init).joined(separator: ", ") + "]"
    _ = try compiler.compile(gestureProbe.replacingOccurrences(of: "[5, -9, 0]", with: full))
    for (from, to) in [
        ("Heading? = nil", "Heading? = 0"), ("Heading? = nil", "Heading? = .other"),
        ("step = .left", "step = .other"), ("step == .left", "step == .other"),
        ("step != nil", "step != 0"), ("step = nil", "step += 1"),
        ("Heading?", "Other?"), ("Heading?", "Heading"), ("up, down", "up, up"),
        ("Set<Int>", "Set<Bool>"), ("Set<Int> = []", "Set<Int> = [1]"),
        ("var taps = 0", "var taps: Set<Int> = []"),
        ("keys.insert(-7)", "keys.insert(-7); keys.insert(8)"),
        ("keys.insert(-7)", "keys.insert(false)"), ("keys.insert(-7)", "keys.remove(-7)"),
        ("keys.contains(-7)", "keys.contains(2147483648)"), ("keys.contains(-7)", "keys.contains(true)"),
        ("keys = []", "keys = [false]"), ("keys = []", "keys = [taps]"),
        ("[5, -9, 0]", String(full.dropLast()) + ", 32]"),
        ("width: -2.75", "width: .nan"), ("height: 4.5", "height: .infinity"),
        ("width: -2.75", "width: -65536.1"), ("width: -2.75", "height: 2"),
        ("offset = .zero", "offset = Other.zero"), ("offset = .zero", "offset = 0")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(gestureProbe.replacingOccurrences(of: from, with: to))
        }
    }
}

private let panelScreen = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct PanelScreen: View {
        @State private var count = 3
        @State private var active = true
        var body: some View {
            GeometryReader { geometry in
                VStack {
                    summary
                    detail("Live", count, width: geometry.size.width)
                    Button("Next") { count += 1; active = !active }
                }
            }
        }

        private var summary: some View {
            HStack {
                Badge(title: "Score", value: count, selected: active)
                Badge(title: "Best", value: 9, selected: false)
            }
        }

        private func detail(_ title: String, _ value: Int, width size: CGFloat) -> some View {
            return Badge(title: title, value: value, selected: active, width: size)
        }
    }

    struct Badge: View {
        let title: String
        let value: Int
        let selected: Bool
        var width: CGFloat? = nil

        var body: some View {
            VStack {
                Text(title)
                Text("\(value)")
                if selected { Text("Active") }
            }
            .frame(width: width ?? 60)
        }
    }
    """#

@Test func snapshotHelperComposition() throws {
    let compiler = Compiler.snapshotView()
    let original = try compiler.compile(panelScreen)
    let implicit = panelScreen.replacingOccurrences(of: "return Badge", with: "Badge")
    #expect(try compiler.compile(implicit) == original)
    let omitted = panelScreen.replacingOccurrences(of: "value: 9, selected: false", with: "value: 9, selected: false, width: nil")
    #expect(try compiler.compile(omitted) == original)
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(panelScreen) }
    for (from, to) in [
        ("detail(\"Live\"", "detail(title: \"Live\""), ("width: geometry", "size: geometry"),
        ("detail(\"Live\", count", "detail(\"Live\", active"),
        ("title: \"Best\"", "title: 4"), ("value: 9", "value: 2147483648"),
        ("selected: false", "selected: 0"), ("width: size", "width: active"),
        ("width: width ?? 60", "width: width ?? selected"), ("width: width ?? 60", "width: count"),
        ("if selected", "if active"), ("Text(title)", "Text(\"\\(count)\")"),
        ("Text(title)", "summary"), ("Text(title)", "Text(value)"),
        ("title: \"Score\", value: count", "value: count, title: \"Score\""),
        ("return Badge(title: title, value: value, selected: active, width: size)",
         "return detail(title, value, width: size)"),
        ("HStack {", "summary; HStack {"), ("summary\n", "summary()\n"),
        ("private var summary", "private var body"),
        ("width size: CGFloat", "width title: CGFloat"),
        ("private var summary", "private var unused: some View { Text(\"Unused\") }; private var summary")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(panelScreen.replacingOccurrences(of: from, with: to))
        }
    }
}

private let layoutProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct LayoutProbe: View {
        @State private var taps = 0
        private let gap: CGFloat = 8
        private let shift: CGFloat = -1.25

        var body: some View {
            GeometryReader { geometry in
                let boardSize = max(200, min(geometry.size.width - 32, geometry.size.height - 120))
                let tileSize = (boardSize - gap * 5) / 4
                VStack {
                    board(boardSize: boardSize, tileSize: tileSize)
                    Button("Next") { taps += 1 }
                    Text("\(taps)")
                }
            }
        }

        private func board(boardSize: CGFloat, tileSize: CGFloat) -> some View {
            ZStack {
                Rectangle().fill(Color(red: 1, green: 0, blue: 0))
                    .frame(width: tileSize, height: tileSize)
                    .offset(x: gap + tileSize, y: shift - abs(tileSize / 2))
            }
            .frame(width: boardSize, height: boardSize)
        }
    }
    """#

@Test func snapshotComputedDimensions() throws {
    let compiler = Compiler.snapshotView()
    let expected = try compiler.compile(layoutProbe)
    let renamed = layoutProbe.replacingOccurrences(of: "gap", with: "spacing")
        .replacingOccurrences(of: "geometry", with: "viewport")
    #expect(try compiler.compile(renamed) == expected)
    _ = try compiler.compile(layoutProbe.replacingOccurrences(of: "let tileSize =", with: "let tileSize: CGFloat ="))
    _ = try compiler.compile(layoutProbe.replacingOccurrences(of: "gap + tileSize", with: "CGFloat(taps) * (gap + tileSize)"))
    _ = try compiler.compile(layoutProbe.replacingOccurrences(of: "ZStack {", with:
        "let edge = tileSize + gap; return ZStack {").replacingOccurrences(of: "gap + tileSize", with: "edge"))
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(layoutProbe) }
}

@Test func snapshotRejectsInvalidLayoutInputs() {
    let compiler = Compiler.snapshotView()
    for (from, to) in [
        ("gap: CGFloat = 8", "gap: CGFloat = taps"), ("gap: CGFloat = 8", "gap: CGFloat = 65537"),
        ("gap: CGFloat = 8", "gap: CGFloat = .nan"), ("shift: CGFloat", "gap: CGFloat"),
        ("let tileSize =", "var tileSize ="), ("let tileSize =", "let tileSize: Int ="),
        ("let tileSize =", "let tileSize = 5; let tileSize ="), ("let boardSize =", "let gap ="),
        ("min(geometry", "min(other"), ("max(200,", "max(width: 200,"),
        ("gap * 5", "taps * 5"), ("gap * 5", "CGFloat(taps) + taps"),
        ("gap * 5", "CGFloat(missing)"), ("gap * 5", "abs(true)"),
        ("gap * 5", "gap % 5"), ("gap * 5", "gap &+ 5"),
        ("gap + tileSize", "geometry.size.width"), ("abs(tileSize / 2)", "abs(tileSize, 2)"),
        ("boardSize - gap * 5", "tileSize"), ("gap * 5", "boardSize()")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(layoutProbe.replacingOccurrences(of: from, with: to))
        }
    }
}

@Test func snapshotLayoutBudgets() throws {
    let compiler = Compiler.snapshotView()
    func repeated(_ count: Int, _ expression: String) -> String {
        let definitions = (0..<count).map { "let local\($0) = \(expression)" }.joined(separator: "\n")
        return layoutProbe.replacingOccurrences(of: "let tileSize =", with: definitions + "\nlet tileSize =")
    }
    _ = try compiler.compile(repeated(30, "boardSize"))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(repeated(31, "boardSize")) }
    var expression = "boardSize"
    for _ in 0..<7 { expression = "(\(expression) + \(expression))" }
    _ = try compiler.compile(repeated(1, expression))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(repeated(1, expression + " + gap")) }
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(repeated(9, expression)) }
}

private let stackProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct StackProbe: View {
        @State private var taps = 0
        private let gap: CGFloat = 8
        private let shift: CGFloat = -1.25

        private let cream = Color(red: 0.97, green: 0.95, blue: 0.90)

        var body: some View {
            ZStack {
                cream
                GeometryReader { geometry in
                    let boardSize = max(200, min(geometry.size.width - 32, geometry.size.height - 120))
                    let tileSize = (boardSize - gap * 5) / 4
                    VStack {
                        board(boardSize: boardSize, tileSize: tileSize)
                        Button("Next") { taps += 1 }
                        Text("\(taps)")
                    }
                }
            }
        }

        private func board(boardSize: CGFloat, tileSize: CGFloat) -> some View {
            ZStack {
                Rectangle().fill(Color(red: 1, green: 0, blue: 0))
                    .frame(width: tileSize, height: tileSize)
                    .offset(x: gap + tileSize, y: shift - abs(tileSize / 2))
            }
            .frame(width: boardSize, height: boardSize)
        }
    }
    """#

@Test func snapshotStackedViewport() throws {
    let compiler = Compiler.snapshotView()
    let expected = try compiler.compile(stackProbe)
    let inline = stackProbe.replacingOccurrences(of: "cream\n", with: "Color(red: 0.97, green: 0.95, blue: 0.90)\n")
    #expect(try compiler.compile(inline) == expected)
    let aligned = stackProbe.replacingOccurrences(of: "ZStack {", with: "ZStack(alignment: .topLeading) {")
    _ = try compiler.compile(aligned)
    for color in ["Color.white", "Color.black", "Color.clear", "cream"] {
        let source = stackProbe.replacingOccurrences(of: "cream\n", with: "\(color)\n")
        _ = try compiler.compile(source)
        let rectangle = stackProbe.replacingOccurrences(of: "Rectangle().fill(Color(red: 1, green: 0, blue: 0))", with: color)
        let fill = stackProbe.replacingOccurrences(of: "Color(red: 1, green: 0, blue: 0)", with: color)
        #expect(try compiler.compile(rectangle) == compiler.compile(fill))
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler.sharedView().compile(stackProbe) }
}

@Test func snapshotBackgroundAndAlignment() throws {
    let compiler = Compiler.snapshotView()
    for color in ["cream", "Color.white", "Color(red: 1, green: 0, blue: 0)"] {
        let source = stackProbe.replacingOccurrences(of: "cream\n", with: "\(color).ignoresSafeArea()\n")
        let bytes = try compiler.compile(source)
        #expect(bytes.contains(Array("FTS3".utf8) + [6, 0]))
    }
    func source(_ child: String) -> String {
        """
        import SwiftUI
        struct Card: View {
            @State private var shown = false
            var body: some View {
                VStack {
                    if shown { \(child) }
                    Text("Score")
                }
            }
        }
        """
    }
    for alignment in ["leading", "center", "trailing"] {
        let child = """
            Text("Game over").font(.subheadline).multilineTextAlignment(.\(alignment))
                .foregroundColor(Color(red: 0.38, green: 0.31, blue: 0.23))
            """
        let bytes = try compiler.compile(source(child))
        #expect(bytes.contains(Array("FTS3".utf8) + [6, 0]))
    }
    for bad in [
        #"Text("x").multilineTextAlignment(.top)"#, #"Text("x").multilineTextAlignment()"#,
        #"Text("x").multilineTextAlignment(alignment: .center)"#,
        #"Text("x").multilineTextAlignment(.center, .leading)"#,
        #"VStack { Text("x") }.multilineTextAlignment(.center)"#,
        #"Text("x").ignoresSafeArea()"#, "Color.white.ignoresSafeArea()"
    ] {
        #expect(throws: CompilerDiagnostic.self, "\(bad)") { try compiler.compile(source(bad)) }
    }
}

@Test func snapshotRequiresProvenProposal() {
    let compiler = Compiler.snapshotView()
    for (from, to) in [
        ("ZStack {", "VStack {"), ("ZStack {", "HStack {"),
        ("cream\n", "Text(\"Background\")\n"), ("cream\n", "Color.unknown\n"),
        ("cream\n", "cream.padding()\n"), ("cream\n", "cream.ignoresSafeArea(edges: .top)\n"),
        ("cream\n", "cream.ignoresSafeArea().ignoresSafeArea()\n"), ("cream\n", "cream.ignoresSafeArea(.all)\n"),
        ("cream\n", "cream.padding().ignoresSafeArea()\n"), ("cream\n", "cream.ignoresSafeArea().padding()\n"),
        ("cream\n", "cream.frame(width: 10)\n"), ("cream\n", "cream; Color.white\n"),
        ("cream\n", "cream; GeometryReader { size in Text(\"Second\") }\n"),
        ("cream\n", "cream; Text(\"Extra\")\n"), ("cream\n", ""),
        ("cream\n", "if taps { cream }\n"), ("cream\n", "taps\n"),
        ("GeometryReader {", "GeometryReader() {"), ("geometry in", "cream in"),
        ("ZStack {", "ZStack { bad in"), ("green: 0.95", "green: 1.1"),
        ("cream\n", "Color(red: 1, blue: 0, green: 0)\n")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(stackProbe.replacingOccurrences(of: from, with: to))
        }
    }
    let shadow = stackProbe.replacingOccurrences(of: "geometry", with: "Color")
        .replacingOccurrences(of: "VStack {", with: "VStack {\nColor.white")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(shadow) }
    let limited = stackProbe.replacingOccurrences(of: "}\n    }\n\n    private func board",
                                                  with: "}.padding()\n    }\n\n    private func board")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(limited) }
}

private let originProbe = #"""
    import SwiftUI
    import Isomer
    import Observation

    struct OriginProbe: View {
        @State private var index = 0
        private let gap: CGFloat = 8

        var body: some View {
            GeometryReader { geometry in
                let boardSize = max(200, min(geometry.size.width - 32, geometry.size.height - 120))
                let tileSize = (boardSize - gap * 5) / 4
                VStack {
                    Rectangle().fill(Color.white)
                        .frame(width: tileSize, height: tileSize)
                        .offset(x: origin(index, tileSize), y: origin(3, tileSize))
                    Button("Next") { index += 1 }
                    Text("\(index)")
                }
            }
        }

        private func origin(_ index: Int, _ tileSize: CGFloat) -> CGFloat {
            gap + CGFloat(index) * (tileSize + gap)
        }
    }
    """#

@Test func scalarLayoutMethods() throws {
    let compiler = Compiler.snapshotView()
    let guest = try compiler.compile(originProbe)
    let explicit = originProbe.replacingOccurrences(of: "gap + CGFloat", with: "return gap + CGFloat")
    #expect(try compiler.compile(explicit) == guest)
    let labeled = originProbe.replacingOccurrences(of: "_ tileSize: CGFloat", with: "size tileSize: CGFloat")
        .replacingOccurrences(of: ", tileSize)", with: ", size: tileSize)")
    #expect(try compiler.compile(labeled) == guest)
    _ = try compiler.compile(originProbe.replacingOccurrences(of: "gap + CGFloat(index) * (tileSize + gap)",
        with: "let stride = tileSize + gap; return gap + CGFloat(index) * stride"))
    for (from, to) in [
        ("origin(index, tileSize)", "origin(tileSize, index)"),
        ("origin(3, tileSize)", "origin(index: 3, tileSize)"),
        ("origin(3, tileSize)", "origin(3)"),
        ("-> CGFloat", "-> some View"),
        ("Rectangle().fill(Color.white)", "origin(index, tileSize)"),
        ("gap + CGFloat(index) * (tileSize + gap)", "Text(\"bad\")"),
        ("gap + CGFloat(index) * (tileSize + gap)", "origin(index, tileSize)"),
        ("gap + CGFloat(index) * (tileSize + gap)", "geometry.size.height"),
        ("gap + CGFloat(index) * (tileSize + gap)", "boardSize"),
        ("gap + CGFloat(index) * (tileSize + gap)", "let stride = tileSize + gap; stride"),
        ("geometry in", "origin in")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(originProbe.replacingOccurrences(of: from, with: to))
        }
    }
}

@Test func scalarLayoutExpansionLimits() throws {
    let compiler = Compiler.snapshotView()
    func nested(_ count: Int, twice: Bool = false) -> String {
        let helpers = (0..<count).map { i in
            let value = i == 0 ? "gap" : "step\(i - 1)()"
            let duplicate = twice ? "let extra = \(value); " : ""
            return "private func step\(i)() -> CGFloat { \(duplicate)return \(value) }"
        }.joined(separator: "\n")
        return originProbe.replacingOccurrences(of: "private func origin", with: helpers + "\nprivate func origin")
            .replacingOccurrences(of: "gap + CGFloat(index) * (tileSize + gap)", with: "step\(count - 1)()")
    }
    _ = try compiler.compile(nested(31))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(nested(32)) }
    _ = try compiler.compile(nested(9, twice: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(nested(10, twice: true)) }
}

@Test func snapshotLayoutFromRowFields() throws {
    let compiler = Compiler.snapshotView()
    let end = try #require(board.range(of: "struct Board")?.lowerBound)
    let source = String(board[..<end]) + """
        struct TilePositions: View {
            @State private var tiles: [Tile] = []
            private let gap: CGFloat = 8

            var body: some View {
                GeometryReader { geometry in
                    let boardSize = max(200, min(geometry.size.width - 32, geometry.size.height - 120))
                    let tileSize = (boardSize - gap * 5) / 4
                    ZStack {
                        ForEach(tiles) { tile in tileView(tile, tileSize: tileSize) }
                    }
                    .frame(width: boardSize, height: boardSize)
                }
            }

            private func origin(_ index: Int, _ tileSize: CGFloat) -> CGFloat {
                gap + CGFloat(index) * (tileSize + gap)
            }

            private func tileView(_ tile: Tile, tileSize: CGFloat) -> some View {
                let x = origin(tile.col, tileSize)
                let y = origin(tile.row, tileSize)
                return Rectangle().fill(Color.white)
                    .frame(width: tileSize, height: tileSize)
                    .offset(x: x, y: y)
            }
        }
        """
    _ = try compiler.compile(source)
    let direct = source.replacingOccurrences(of: "origin(tile.col, tileSize)",
        with: "gap + CGFloat(tile.col) * (tileSize + gap)")
    _ = try compiler.compile(direct)
    for (from, to) in [
        ("tile.col", "tile.entering"), ("tile.col", "tile.merging"),
        ("tile.col", "tile.missing"), ("tile.col", "other.col"),
        ("let x =", "let tile = tileSize; let x ="),
        ("width: boardSize", "width: CGFloat(tile.row)"),
        ("CGFloat(index)", "CGFloat(tile.row)")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
    for value in ["tile.col", "CGFloat(tile.merging)", "CGFloat(tile.entering)"] {
        #expect(throws: CompilerDiagnostic.self) {
            try compiler.compile(direct.replacingOccurrences(of: "CGFloat(tile.col)", with: value))
        }
    }
}

@Test func snapshotLayoutAssignments() throws {
    let compiler = Compiler.snapshotView()
    let end = try #require(board.range(of: "struct Board")?.lowerBound)
    let source = String(board[..<end]) + """
        struct TileEntry: View {
            @State private var tiles: [Tile] = []
            private let gap: CGFloat = 8

            var body: some View {
                GeometryReader { geometry in
                    let boardSize = max(200, min(geometry.size.width - 32, geometry.size.height - 120))
                    let tileSize = (boardSize - gap * 5) / 4
                    ZStack {
                        ForEach(tiles) { tile in tileView(tile, tileSize: tileSize) }
                    }
                    .frame(width: boardSize, height: boardSize)
                }
            }

            private func origin(_ index: Int, _ tileSize: CGFloat) -> CGFloat {
                gap + CGFloat(index) * (tileSize + gap)
            }

            private func tileView(_ tile: Tile, tileSize: CGFloat) -> some View {
                var x = origin(tile.col, tileSize)
                var y = origin(tile.row, tileSize)
                var width = tileSize
                var height = tileSize
                switch tile.entering {
                case .left: x += tileSize + gap
                case .right: x -= tileSize + gap
                case .up: y += tileSize + gap
                case .down: y -= tileSize + gap
                case nil: break
                }
                return Rectangle().fill(Color.white)
                    .frame(width: width, height: height)
                    .offset(x: x, y: y)
            }
        }
        """
    _ = try compiler.compile(source)
    let edits = source.replacingOccurrences(of: "case .left: x += tileSize + gap",
        with: "case .left: x += tileSize + gap; width = x; height -= gap; x = y")
        .replacingOccurrences(of: "switch tile.entering", with: "let initial = x; x = initial; switch tile.entering")
    _ = try compiler.compile(edits)
    // Multiple assignments in a single arm still share the layout budget.
    let large = Array(repeating: "x += gap", count: 640).joined(separator: "; ")
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(source.replacingOccurrences(of: "x += tileSize + gap", with: large))
    }
    for (from, to) in [
        ("var x =", "let x ="),
        ("x += tileSize", "tileSize += tileSize"),
        ("x += tileSize", "gap += tileSize"),
        ("x += tileSize", "tile.col += 1"),
        ("x += tileSize", "x += tile.row"),
        ("x += tileSize", "x += tile.merging"),
        ("x += tileSize", "x += missing"),
        ("x += tileSize", "x *= tileSize"),
        ("var width = tileSize", "var tile = tileSize"),
        ("var x =", "var x: Int ="),
        ("x += tileSize", "tiles = []"),
        ("switch tile.entering", "switch tile.value"),
        ("case .left:", "case .missing:"),
        ("case .left:", "case .left where true:"),
        ("case .left: x += tileSize + gap", "case .left: x += tileSize; tiles = []"),
        ("case .left:", "case .right:"),
        ("case .left:", "case .left, .right:"),
        ("case nil: break", ""),
        ("case nil: break", "default: break"),
        ("case nil: break", "case nil: return Rectangle()"),
        ("return Rectangle()", "Rectangle()")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
}

@Test func snapshotLayoutConditions() throws {
    let compiler = Compiler.snapshotView()
    let end = try #require(board.range(of: "struct Board")?.lowerBound)
    let source = String(board[..<end]) + """
        struct Preview: View {
            @State private var tiles: [Tile] = []
            @State private var offset = CGSize.zero
            @State private var heading: Direction? = nil
            @State private var moving: Set<Int> = []
            var body: some View {
                ZStack { ForEach(tiles) { tile in face(tile) } }
            }
            private func face(_ tile: Tile) -> some View {
                var x: CGFloat = 0
                if let direction = heading {
                    if moving.contains(tile.id) || tile.merging {
                        x += offset.width
                    } else {
                        let delta = abs(offset.height) / 2
                        switch direction {
                        case .left: x -= delta
                        case .right: x += delta
                        case .up: break
                        case .down: break
                        }
                    }
                }
                return Rectangle().fill(Color.white).offset(x: x, y: 0)
            }
        }
        """
    _ = try compiler.compile(source)
    _ = try compiler.compile(source.replacingOccurrences(of: "|| tile.merging", with: "&& !tile.merging"))
    for (from, to) in [
        ("let direction = heading", "let direction = offset"),
        ("let direction = heading", "let tile = heading"),
        ("let direction = heading", "let x = heading"),
        ("moving.contains(tile.id)", "moving.contains(tile.merging)"),
        ("moving.contains(tile.id)", "moving.contains(tile.entering)"),
        ("moving.contains(tile.id)", "tiles.contains(tile.id)"),
        ("|| tile.merging", "|| tile.value"),
        ("case .up: break", "case nil: break"),
        ("case .up: break", "case .down: break"),
        ("case .up: break", ""),
        ("x += offset.width", "x += offset.depth"),
        ("x += offset.width", "offset.width = 1"),
        ("x += offset.width", "x += delta"),
        ("x: x, y: 0", "x: x, y: delta"),
        ("x: x, y: 0", "x: x, y: direction"),
        ("var x: CGFloat", "let x: CGFloat")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
    func nested(_ count: Int) -> String {
        let body = String(repeating: "if tile.merging { ", count: count)
            + "x += offset.width" + String(repeating: " }", count: count)
        return source.replacingOccurrences(of: "x += offset.width", with: body)
    }
    _ = try compiler.compile(nested(6))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(nested(7)) }
}

@Test func snapshotChildColorSwitch() throws {
    let compiler = Compiler.snapshotView()
    let end = try #require(board.range(of: "struct Board")?.lowerBound)
    let source = String(board[..<end]) + """
        struct Palette: View {
            @State private var tiles: [Tile] = []
            var body: some View {
                ZStack { ForEach(tiles) { tile in Face(value: tile.value) } }
            }
        }
        struct Face: View {
            let value: Int
            var body: some View {
                Rectangle().fill(shade)
            }
            private var shade: Color {
                switch value {
                case -1: return Color.white
                case 2: return Color(red: 0.5, green: 1, blue: 0)
                default: return Color.clear
                }
            }
        }
        """
    _ = try compiler.compile(source)
    _ = try compiler.compile(source.replacingOccurrences(of: "tile.value", with: "2"))
    _ = try compiler.compile(source.replacingOccurrences(of: "return ", with: ""))
    for (from, to) in [
        ("case 2:", "case -1:"),
        ("case 2:", "case 2, 3:"),
        ("case 2:", "case value:"),
        ("case 2:", "case 2147483648:"),
        ("default: return Color.clear", ""),
        ("switch value", "switch tile.value"),
        ("switch value", "switch missing"),
        ("return Color.clear", "return shade"),
        ("return Color.clear", "return 1"),
        ("green: 1", "green: 1.1"),
        ("red: 0.5", "red: value"),
        ("var shade:", "var value:"),
        ("var shade:", "var Color:"),
        ("var shade: Color", "var shade: CGFloat"),
        ("shade: Color {", "shade: Color { let a = 1;")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
    func cases(_ count: Int) -> String {
        let arms = (0..<count).map { "case \($0): return Color.white" }.joined(separator: "\n")
        return source.replacingOccurrences(of: "case -1: return Color.white", with: arms)
            .replacingOccurrences(of: "case 2: return Color(red: 0.5, green: 1, blue: 0)", with: "")
    }
    _ = try compiler.compile(cases(64))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(cases(65)) }
}

@Test func snapshotTextStyles() throws {
    let source = #"""
        import SwiftUI
        import Isomer
        import Observation

        struct Score: View {
            @State private var value = 0
            var body: some View {
                VStack {
                    Text("Title").font(.caption2.weight(.bold)).foregroundColor(.white)
                    Text("\(value)")
                        .font(.system(size: value < 128 ? 28 : (value < 1024 ? 23 : 18), weight: .black, design: .rounded))
                        .foregroundColor(value <= 4 ? Color(red: 0.45, green: 0.38, blue: 0.31) : .white)
                    Text("Next").fontWeight(.regular)
                }
            }
        }
        """#
    let compiler = Compiler.snapshotView()
    _ = try compiler.compile(source)
    let sizes = "value < 128 ? 28 : (value < 1024 ? 23 : 18)"
    for size in ["0", "65536", "value >= -1 ? 1.5 : 0"] {
        _ = try compiler.compile(source.replacingOccurrences(of: sizes, with: size))
    }
    for (from, to) in [
        ("value < 128", "missing < 128"), ("value < 128", "value < 1.5"),
        ("value < 128", "value < 2147483648"), ("value < 128", "value + 2"),
        ("? 23 : 18", "? 23 : -1"), ("? 28 :", "? 65537 :"),
        ("? 23 : 18", "? true : 18"), ("value <= 4", "value == true"),
        ("red: 0.45", "red: 1.5"), (": .white)", ": .missing)"),
        (".caption2.weight(.bold)", ".caption2.weight(.heavy)"),
        (".fontWeight(.regular)", ".fontWeight(.ultraLight)"),
        ("weight: .black", "weight: .semibold"), ("design: .rounded", "design: .monospaced"),
        ("weight: .black, design: .rounded", "design: .rounded, weight: .black"),
        ("weight: .black", "weight: .black, weight: .bold"), ("system(size:", "system(height:")
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
    func nested(_ count: Int) -> String {
        let expression = String(repeating: "value == 0 ? 1 : ", count: count) + "2"
        return source.replacingOccurrences(of: sizes, with: expression)
    }
    _ = try compiler.compile(nested(8))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(nested(9)) }
}

@Test func snapshotLiteralRange() throws {
    let source = #"""
        import SwiftUI
        import Isomer
        import Observation

        struct Cells: View {
            @State private var count = 0
            var body: some View {
                ZStack {
                    ForEach(0..<16, id: \.self) { index in
                        Rectangle().fill(Color.white)
                            .offset(x: origin(index % 4), y: origin(index / 4))
                    }
                    Text("\(count)")
                }
            }
            private func origin(_ index: Int) -> CGFloat {
                8 + CGFloat(index) * 70
            }
        }
        """#
    let compiler = Compiler.snapshotView()
    for range in ["0..<16", "-3..<29", "-2147483648 ..< -2147483647", "2147483646..<2147483647"] {
        _ = try compiler.compile(source.replacingOccurrences(of: "0..<16", with: range))
    }
    for (from, to) in [
        ("0..<16", "0..<0"), ("0..<16", "4..<1"), ("0..<16", "0..<33"),
        ("0..<16", "-2147483648..<2147483647"), ("0..<16", "0..<2147483648"),
        ("0..<16", "0...15"), ("0..<16", "0..<count"),
        (#"id: \.self"#, #"id: \.value"#), (#"id: \.self"#, #"by: \.self"#),
        (#", id: \.self"#, ""), ("index % 4", "index % 0"), ("index / 4", "index / 0"),
        ("index % 4", "index % count"), ("index / 4", "count / 4"),
        ("index in", "count in"), (#"Text("\(count)")"#, #"Text("\(index)")"#),
        ("Rectangle()", #"VStack { ForEach(0..<2, id: \.self) { n in Text("X") } }"#)
    ] {
        #expect(throws: CompilerDiagnostic.self, "accepted \(to)") {
            try compiler.compile(source.replacingOccurrences(of: from, with: to))
        }
    }
    for op in ["%", "/"] {
        let invalid = source.replacingOccurrences(of: "0..<16", with: "-2147483648 ..< -2147483647")
            .replacingOccurrences(of: "index \(op) 4", with: "index \(op) -1")
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid) }
    }
    let many = String(repeating: "Text(\"A\")\n", count: 65)
    #expect(throws: CompilerDiagnostic.self) {
        try compiler.compile(source.replacingOccurrences(of: "Rectangle()", with: many + "Rectangle()"))
    }
}

@Test func snapshotComplementaryFilters() throws {
    let source = #"""
        import SwiftUI
        import Isomer
        import Observation

        struct Row: Identifiable {
            let id: Int
            var active = false
            var marked = false
        }

        struct Pairs: View {
            @State private var rows: [Row] = []
            var body: some View {
                VStack {
                    ForEach(rows.filter { $0.active }) { row in Text("First \(row.id)") }
                    ForEach(rows.filter { !$0.active }) { row in Text("First \(row.id)") }
                    ForEach(rows.filter { !$0.marked }) { row in Text("Last \(row.id)") }
                    ForEach(rows.filter { $0.marked }) { row in Text("Last \(row.id)") }
                }
            }
        }
        """#
    let compiler = Compiler.snapshotView()
    _ = try compiler.compile(source)
    _ = try compiler.compile(source.replacingOccurrences(of: "$0.active", with: "item.active")
        .replacingOccurrences(of: "filter { item", with: "filter { item in item")
        .replacingOccurrences(of: "filter { !item", with: "filter { item in !item"))
    let second = #"ForEach(rows.filter { !$0.active }) { row in Text("First \(row.id)") }"#
    let missing = source.replacingOccurrences(of: second, with: "")
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(missing) }
    for (from, to) in [
        ("!$0.active", "$0.active"), ("!$0.active", "!$0.marked"),
        ("!$0.active", "!$0.absent"), ("!$0.active", "$0.id"),
        ("!$0.active", "$0.id > 0"), ("!$0.active", "!rows.active"),
        ("!$0.active", "!$0.active && $0.marked"),
        ("rows.filter", "others.filter"), ("rows.filter", "rows.map"),
        ("row in", "other in"), ("First", "Second"), ("row.id", "row.active"),
        ("ForEach", "Text(\"separator\")\nForEach")
    ] {
        let different = second.replacingOccurrences(of: from, with: to)
        #expect(throws: CompilerDiagnostic.self, "accepted \(different)") {
            try compiler.compile(source.replacingOccurrences(of: second, with: different))
        }
    }
}

@Test func snapshotRoundedClipAndDefaultShadow() throws {
    let compiler = Compiler.snapshotView()
    func source(_ modifiers: String) -> String {
        """
        import SwiftUI
        struct Panel: View {
            @State private var shown = false
            var body: some View {
                VStack {
                    if shown { Text("Card")\(modifiers) }
                    Button("Show") { shown = true }
                }
            }
        }
        """
    }
    for modifier in [".cornerRadius(0)", ".shadow(radius: 65536)", ".cornerRadius(16).shadow(radius: 8)",
                     ".shadow(radius: 2.25).cornerRadius(0.5)"] {
        let bytes = try compiler.compile(source(modifier))
        #expect(bytes.contains(Array("FTS3".utf8) + [6, 0]))
    }
    for modifier in [
        ".cornerRadius()", ".cornerRadius(radius: 8)", ".cornerRadius(8, antialiased: false)",
        ".shadow()", ".shadow(10)", ".shadow(color: .black, radius: 8)", ".shadow(radius: 8, x: 1)",
        ".shadow(radius: 4, radius: 5)", ".clipShape(Circle())"
    ] {
        #expect(throws: CompilerDiagnostic.self, "\(modifier)") { try compiler.compile(source(modifier)) }
    }
    for radius in ["-1", "65536.5", "true", "shown", ".nan", ".infinity", "1e999"] {
        for modifier in [".cornerRadius(\(radius))", ".shadow(radius: \(radius))"] {
            #expect(throws: CompilerDiagnostic.self, "\(modifier)") { try compiler.compile(source(modifier)) }
        }
    }
}
