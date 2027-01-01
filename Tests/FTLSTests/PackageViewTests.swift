import FTLS
import Testing

private let app = """
    import SwiftUI
    @main struct TapApp: App {
        var body: some Scene { WindowGroup { Taps() } }
    }
    """
private let screen = #"""
    import SwiftUI
    import Rules
    struct Taps: View {
        @State private var count = 0
        var body: some View {
            VStack {
                Text("Taps \(count)")
                Button("Next") { count = increment(count) }
            }
        }
    }
    """#
private let increment = "public func increment(_ n: Int) -> Int { n + 1 }"
private let stepPath = "Sources/Rules/Step.swift"
private let appPath = "Sources/Counter/App.swift"
private let viewPath = "Sources/Counter/Screen.swift"

private func viewPackage(_ source: String = increment, entry: String = app,
                         view: String = screen, reverse: Bool = false) throws -> WasmPackageSession {
    let product = WasmPackageSession.Product(package: "demo", name: "TapKit", target: "Counter", kind: .snapshotView)
    let files = [SourceFile(name: appPath, source: entry), SourceFile(name: viewPath, source: view)]
    return try WasmPackageSession(product: product, targets: [
        .init("Rules", sources: [.init(name: stepPath, source: source)]),
        .init("Counter", dependencies: ["Rules"], sources: reverse ? Array(files.reversed()) : files),
    ])
}

private let positioned = """
    import SwiftUI
    import Foundation
    struct Taps: View {
        @State private var drag: CoreGraphics.CGSize = .zero
        private let inset: CoreGraphics.CGFloat = 6.125
        var body: some View {
            Text("Tile").offset(x: drag.width, y: inset)
        }
    }
    """

@Test func snapshotGeometryOwnership() throws {
    var implicit = try viewPackage(view: positioned.replacing("import Foundation\n", with: "")
        .replacing("CoreGraphics.", with: ""))
    let expected = try implicit.compile().bytes
    for owner in ["Foundation", "CoreGraphics"] {
        let source = positioned.replacing("import Foundation", with: "import " + owner)
        var project = try viewPackage(view: source, reverse: true)
        #expect(try project.compile().bytes == expected)
        let explicit = source.replacing(": CoreGraphics.CGSize = .zero", with: " = CoreGraphics.CGSize.zero")
        try project.update(.init(name: viewPath, source: explicit), in: "Counter")
        #expect(try project.compile().bytes == expected)
    }
}

@Test func snapshotSDKAvailability() throws {
    let manifest = """
    // swift-tools-version: 6.2
    import PackageDescription
    let package = Package(name: "Local", products: [
        .executable(name: "ReadFlag", targets: ["ReadFlag"])
    ], targets: [
        .target(name: "CoreGraphics"),
        .executableTarget(name: "ReadFlag", dependencies: ["CoreGraphics"])
    ])
    """
    do {
        _ = try WasmPackageSession.Manifest(.init(name: "Package.swift", source: manifest),
            paths: ["Sources/CoreGraphics/Flag.swift", "Sources/ReadFlag/main.swift"])
        Issue.record("accepted a target shadowing an SDK module")
    } catch let issue as CompilerDiagnostic {
        #expect(issue.line == 6)
        #expect(issue.message.hasPrefix("FTLS reserves 'CoreGraphics'"))
    }
    let provided = ["CoreGraphics", "Foundation", "FoundationEssentials", "FoundationNetworking",
                    "FoundationInternationalization", "IsomerFoundationInternationalization",
                    "WASILibc", "IsomerDispatchTime", "Observation"]
    for name in provided {
        let product = WasmPackageSession.Product(package: "probe", name: "Probe", target: name, kind: .snapshotView)
        do {
            _ = try WasmPackageSession.Selection(product: product, targets: [.init(name: name, paths: [appPath])])
            Issue.record("selected reserved SDK name \(name)")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.message.contains("FTLS reserves '\(name)'"))
        }
        #expect(throws: CompilerDiagnostic.self) {
            var project = try WasmPackageSession(product: product, targets: [
                .init(name, sources: [.init(name: appPath, source: app + "\n" + screen)])])
            _ = try project.compile()
        }
    }
    let conditions = provided.map { "canImport(\($0))" } + ["!canImport(MapKit)", "!canImport(UIKit)"]
    func wrapped(_ text: String) -> String {
        "#if " + conditions.joined(separator: " && ") + "\n" + text + "\n#else\nimport WrongSDK\n#endif"
    }
    var viaSDK = try viewPackage(wrapped(increment), view: wrapped(screen))
    var direct = try viewPackage()
    #expect(try viaSDK.compile().bytes == direct.compile().bytes)
}

@Test func unsupportedSnapshotSDKUse() throws {
    var project = try viewPackage(view: positioned)
    let original = try project.compile().bytes
    for (needle, replacement, name, line) in [
        (": CoreGraphics.CGSize = .zero", " = Date()", "Date", 4),
        (": CoreGraphics.CGSize = .zero", ": URL? = nil", "URL", 4),
        ("CoreGraphics.CGSize", "CoreGraphics.CGPoint", "CGPoint", 4),
        ("6.125", "URLSession.shared", "URLSession", 5),
        ("6.125", "Foundation.URLSession.shared", "Foundation.URLSession", 5),
        ("drag.width", "Calendar.current", "Calendar", 7),
    ] {
        let source = positioned.replacing(needle, with: replacement)
        try project.update(.init(name: viewPath, source: source), in: "Counter")
        do {
            _ = try project.compile()
            Issue.record("unexpected SDK use \(name)")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == viewPath)
            #expect(issue.line == line)
            #expect(issue.message.contains(name))
        }
    }
    try project.update(.init(name: viewPath, source: positioned), in: "Counter")
    #expect(try project.compile().bytes == original)
}

@Test func snapshotUnmodelledNumericConversions() throws {
    for statement in [
        "private let doubles: [Double] = [1.5]\n    private let sizes: [CGFloat] = doubles",
        "private func mutate(_ size: inout CGFloat) {}",
        "private func pick(_ x: CGFloat) -> Int { 1 }\n    private func pick(_ x: Double) -> Int { 2 }",
        "private let amount: Double = 1.5\n    private let mixed: CGFloat = amount + inset",
    ] {
        let input = positioned.replacing("var body:", with: statement + "\n    var body:")
        var project = try viewPackage(view: input)
        #expect(throws: CompilerDiagnostic.self) { _ = try project.compile() }
    }
}

@Test func wasmPackageSnapshotLibraryEdits() throws {
    var workspace = try viewPackage()
    let original = try workspace.compile()
    #expect(original.modules.map(\.name) == ["Rules", "Counter"])
    #expect(original.modules.map(\.metrics.filesParsed) == [1, 2])
    #expect(original.modules.last?.exports == ["memory", "ftls_plan3", "ftls_action3_0"])
    let plusThree = increment.replacing("+ 1", with: "+ 3")
    try workspace.update(.init(name: stepPath, source: plusThree), in: "Rules")
    let changed = try workspace.compile()
    #expect(changed.bytes != original.bytes)
    #expect(changed.modules.map(\.metrics.filesParsed) == [1, 0])
    var fresh = try viewPackage(plusThree, reverse: true)
    #expect(try fresh.compile().bytes == changed.bytes)
    for (source, expectedFile) in [
        (increment.replacing("+ 1", with: "+ missing"), stepPath),
        (increment.replacing("Int", with: "Int32"), viewPath),
        (increment.replacing("public ", with: ""), viewPath),
        (increment.replacing("increment", with: "other"), viewPath),
    ] {
        try workspace.update(.init(name: stepPath, source: source), in: "Rules")
        do {
            _ = try workspace.compile()
            Issue.record("accepted an invalid library edit")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == expectedFile)
        }
        #expect(workspace.lastSuccessfulBuild?.bytes == changed.bytes)
    }
    try workspace.update(.init(name: stepPath, source: increment), in: "Rules")
    #expect(try workspace.compile().bytes == original.bytes)
}

@Test func wasmPackageSnapshotScopeAndDiagnostics() throws {
    let shadow = screen.replacing("var body:", with: "@State private var increment = 0\n    var body:")
    for (entry, view, path) in [
        (app, shadow, viewPath),
        (app.replacing("Taps()", with: "Absent()"), screen, appPath),
        (app + "\nfunc unused() {}", screen, appPath),
        (app, screen.replacing("import Rules", with: "import Missing"), viewPath),
        ("import Rules\n" + app, screen.replacing("import Rules", with: ""), viewPath),
        (app, screen.replacing("increment(count)", with: "ftls_action2_0(count)"), viewPath),
        (app, screen.replacing("increment(count)", with: "increment(true)"), viewPath),
    ] {
        var workspace = try viewPackage(entry: entry, view: view)
        do {
            _ = try workspace.compile()
            Issue.record("accepted an invalid snapshot target")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == path)
        }
        #expect(workspace.lastSuccessfulBuild == nil)
    }
    #expect(throws: CompilerDiagnostic.self) { try Compiler.snapshotView().compile(screen) }
}

@Test func wasmPackageSnapshotVisibilityAndRelocation() throws {
    let product = WasmPackageSession.Product(package: "demo", name: "TapKit", target: "Counter", kind: .snapshotView)
    let path = "Sources/Base/Delta.swift"
    let base = "public func delta(_ n: Int) -> Int { n + 1 }"
    let facade = "import Base\npublic func increment(_ n: Int) -> Int { delta(n) }"
    func make(_ source: String) throws -> WasmPackageSession {
        try WasmPackageSession(product: product, targets: [
            .init("Counter", dependencies: ["Rules"], sources: [
                .init(name: appPath, source: app), .init(name: viewPath, source: screen),
            ]),
            .init("Rules", dependencies: ["Base"], sources: [.init(name: stepPath, source: facade)]),
            .init("Base", sources: [.init(name: path, source: source)]),
        ])
    }
    var project = try make(base)
    let original = try project.compile()
    let moved = "func unused(_ n: Int) -> Int { n - 1 }\n" + base
    try project.update(.init(name: path, source: moved), in: "Base")
    let edited = try project.compile()
    var fresh = try make(moved)
    #expect(edited.bytes != original.bytes)
    #expect(try fresh.compile().bytes == edited.bytes)
    #expect(edited.modules.last?.metrics.filesParsed == 2)
    for view in [screen.replacing("increment", with: "delta"), "import Base\n" + screen] {
        try project.update(.init(name: viewPath, source: view), in: "Counter")
        #expect(throws: CompilerDiagnostic.self) { try project.compile() }
        #expect(project.lastSuccessfulBuild?.bytes == edited.bytes)
    }
    try project.update(.init(name: viewPath, source: screen), in: "Counter")
    try project.remove(path)
    #expect(throws: CompilerDiagnostic.self) { try project.compile() }
    try project.update(.init(name: path, source: base), in: "Base")
    #expect(try project.compile().bytes == original.bytes)
}

@Test func wasmPackageSnapshotConditionsAndSignatures() throws {
    let conditional = """
        #if SWIFT_PACKAGE && canImport(SwiftUI) && canImport(Rules) && !canImport(Unavailable)
        \(screen)
        #else
        import Unavailable
        #endif
        """
    var project = try viewPackage(view: conditional)
    let bytes = try project.compile().bytes
    var direct = try viewPackage()
    #expect(try direct.compile().bytes == bytes)
    for extra in [
        "func unsupported(_ value: Float) -> Float { value }",
        "func unsupported(_ value: Int, _ by: Int) -> Int { value + by }",
        "func unsupported() {}",
    ] {
        try project.update(.init(name: stepPath, source: increment + "\n" + extra), in: "Rules")
        do {
            _ = try project.compile()
            Issue.record("accepted a function outside the snapshot ABI")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == stepPath)
            #expect(issue.line == 2)
        }
        #expect(project.lastSuccessfulBuild?.bytes == bytes)
    }
}

@Test func wasmPackageSnapshotSingleSourceEntryOrder() throws {
    var project = try viewPackage()
    let expected = try project.compile()
    try project.remove(appPath)
    let entry = app.replacing("import SwiftUI\n", with: "")
    let first = screen.replacing("struct Taps:", with: entry + "\nstruct Taps:")
    for text in [first, screen + "\n" + entry] {
        try project.update(.init(name: viewPath, source: text), in: "Counter")
        let current = try project.compile()
        #expect(current.bytes == expected.bytes)
        #expect(current.modules.last?.metrics.filesParsed == 1)
    }
    for text in [screen, first + "\n" + entry, first.replacing("Taps()", with: "Unknown()")] {
        try project.update(.init(name: viewPath, source: text), in: "Counter")
        #expect(throws: CompilerDiagnostic.self) { try project.compile() }
        #expect(project.lastSuccessfulBuild?.bytes == expected.bytes)
    }
}

@Test func wasmPackageValidatesThePreviewRoot() throws {
    for navigation in [false, true] {
        let root = navigation ? "NavigationStack { Taps() }" : "Taps()"
        let entry = app.replacing("Taps()", with: root)
        var project = try viewPackage(entry: entry)
        let expected = try project.compile().bytes
        let independent = navigation ? "Taps()" : "NavigationStack { Taps() }"
        try project.update(.init(name: appPath, source: entry + "\n#Preview { \(independent) }"), in: "Counter")
        #expect(try project.compile().bytes == expected)
        let preview = "\n#Preview { \(root) }"
        try project.update(.init(name: appPath, source: entry + preview), in: "Counter")
        #expect(try project.compile().bytes == expected)
        for invalid in [
            "#Preview { Other() }",
            "#Preview { NavigationStack { Unknown() } }",
            "#Preview { \(root); sideEffect() }", "#Preview { \(root) }\(preview)",
            "#Editor { \(root) }", "# Preview { \(root) }",
        ] {
            try project.update(.init(name: appPath, source: entry + "\n" + invalid), in: "Counter")
            do {
                _ = try project.compile()
                Issue.record("accepted \(invalid)")
            } catch let issue as CompilerDiagnostic {
                #expect(issue.file == appPath)
            }
            #expect(project.lastSuccessfulBuild?.bytes == expected)
        }
        try project.remove(appPath)
        let combined = screen + "\n" + entry.replacing("import SwiftUI\n", with: "") + preview
        try project.update(.init(name: viewPath, source: combined), in: "Counter")
        #expect(try project.compile().bytes == expected)
    }
}

@Test func wasmPackageReadOnlyScreen() throws {
    let product = WasmPackageSession.Product(package: "demo", name: "ReadOnly", target: "Screen", kind: .snapshotView)
    let source = """
        import SwiftUI
        @main struct Pages: App {
            var body: some Scene { WindowGroup { Page() } }
        }
        struct Page: View {
            var body: some View { Text("Welcome").padding() }
        }
        #Preview { Page() }
        """
    let path = "Sources/Screen/Main.swift"
    var package = try WasmPackageSession(product: product, targets: [
        .init("Screen", sources: [.init(name: path, source: source)])
    ])
    let build = try package.compile()
    #expect(build.modules.last?.exports == ["memory", "ftls_plan3"])
    let bad = source.replacing("Text(\"Welcome\").padding()", with: "Button(\"Tap\") { missing += 1 }")
    try package.update(.init(name: path, source: bad), in: "Screen")
    #expect(throws: CompilerDiagnostic.self) { try package.compile() }
    #expect(package.lastSuccessfulBuild?.bytes == build.bytes)
}

private let childScreen = screen.replacing("VStack {", with: "VStack {\n            Badge()") + """

    struct Badge: View {
        var body: some View { Text("Local") }
    }
    """

@Test func packagePreviewsDoNotChooseTheRoot() throws {
    let path = "Sources/Counter/Preview.swift"
    let preview = "\n#Preview(\"One badge\") { Badge() }"
    let additional = "import SwiftUI" + preview
    for reverse in [false, true] {
        var package = try viewPackage(view: childScreen, reverse: reverse)
        let expected = try package.compile()
        #expect(expected.modules.last?.exports == ["memory", "ftls_plan3", "ftls_action3_0"])
        try package.update(.init(name: viewPath, source: childScreen + preview), in: "Counter")
        #expect(try package.compile().bytes == expected.bytes)
        try package.update(.init(name: path, source: additional), in: "Counter")
        #expect(try package.compile().bytes == expected.bytes)
        try package.update(.init(name: path, source: "import SwiftUI\n#Preview { Taps() }"), in: "Counter")
        #expect(try package.compile().bytes == expected.bytes)
        try package.remove(appPath)
        let entry = app.replacing("import SwiftUI\n", with: "")
        for source in [childScreen + "\n" + entry, childScreen.replacing("struct Taps:", with: entry + "\nstruct Taps:")] {
            try package.update(.init(name: viewPath, source: source), in: "Counter")
            #expect(try package.compile().bytes == expected.bytes)
        }
    }
}

@Test func previewOnlyViewsAreCheckedSeparately() throws {
    let helpers = """

        struct Local: View {
            var body: some View { Caption() }
        }
        struct Caption: View {
            var body: some View { Text("Preview") }
        }
        """
    let preview = "\n#Preview { Local() }"
    for inApp in [false, true] {
        var package = try viewPackage()
        let launch = try package.compile()
        let source = screen + helpers + (inApp ? "" : preview)
        if inApp { try package.update(.init(name: appPath, source: app + preview), in: "Counter") }
        try package.update(.init(name: viewPath, source: source), in: "Counter")
        #expect(try package.compile().bytes == launch.bytes)
        for body in ["Unknown()", "Text(count)", "Local()", "Button(\"Act\") { count += 1 }"] {
            let edit = source.replacing("Text(\"Preview\")", with: body)
            try package.update(.init(name: viewPath, source: edit), in: "Counter")
            do {
                _ = try package.compile()
                Issue.record("accepted preview body \(body)")
            } catch let error as CompilerDiagnostic {
                #expect(error.file == viewPath)
            }
            #expect(package.lastSuccessfulBuild?.bytes == launch.bytes)
        }
        try package.update(.init(name: viewPath, source: source.replacing("Preview\")", with: "Edited\")")), in: "Counter")
        #expect(try package.compile().bytes == launch.bytes)
        try package.update(.init(name: appPath, source: app), in: "Counter")
        try package.update(.init(name: viewPath, source: screen + helpers), in: "Counter")
        #expect(throws: CompilerDiagnostic.self) { try package.compile() }
    }
}

@Test func packagePreviewFailuresKeepOriginalLocation() throws {
    let path = "Sources/Counter/Preview.swift"
    var package = try viewPackage(view: childScreen)
    let bytes = try package.compile().bytes
    for (line, suffix) in [
        (3, "#Preview { Unknown() }"),
        (3, "#Preview { Badge(text: \"x\") }"),
        (3, "#Preview { Taps(); Badge() }"),
        (3, "#Preview(\"Title\", traits: .landscapeLeft) { Badge() }"),
        (3, "#Preview(makeName()) { Taps() }"),
        (3, "#Other { Taps() }"),
        (4, "#Preview { Badge() }\n#Preview { Taps() }"),
        (4, "#Preview { Badge() }\nfunc hidden() {}"),
        (4, "#Preview {\n    sideEffect()\n}"),
        (5, "#Preview {\n    Taps()\n    sideEffect()\n}"),
    ] {
        let text = "// Preview\nimport SwiftUI\n" + suffix
        try package.update(.init(name: path, source: text), in: "Counter")
        do {
            _ = try package.compile()
            Issue.record("accepted \(text)")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == path)
            #expect(issue.line == line, "\(issue)")
        }
        #expect(package.lastSuccessfulBuild?.bytes == bytes)
    }
    try package.update(.init(name: path, source: "import SwiftUI\n#Preview { Badge() }"), in: "Counter")
    #expect(try package.compile().bytes == bytes)
}

@Test func packageInactiveSnapshotSources() throws {
    let path = "Sources/Counter/Platform.swift"
    var package = try viewPackage()
    let expected = try package.compile().bytes
    for condition in ["os(iOS)", "!os(WASI)", "canImport(Missing)",
                      "!(canImport(Swift) && canImport(SwiftUI) && canImport(Rules))"] {
        let file = "#if \(condition)\nimport UIKit\nstruct NativeOnly {}\n#endif"
        try package.update(.init(name: path, source: file), in: "Counter")
        #expect(try package.compile().bytes == expected)
    }
    for condition in ["os(WASI)", "canImport(SwiftUI)", "!SWIFT_PACKAGE", "SWIFT_PACKAGE && os(iOS)",
                      "os(Imaginary)", "arch(arm64)", "false", "CUSTOM", "swift(>=6)", "canImport(A.B)"] {
        let file = "// native\n#if \(condition)\nimport UIKit\n#endif"
        try package.update(.init(name: path, source: file), in: "Counter")
        do {
            _ = try package.compile()
            Issue.record("unexpected omission for \(condition)")
        } catch let issue as CompilerDiagnostic {
            #expect(issue.file == path)
            #expect(issue.line == (condition == "os(WASI)" || condition == "canImport(SwiftUI)" ? 3 : 2))
        }
        #expect(package.lastSuccessfulBuild?.bytes == expected)
    }
}
