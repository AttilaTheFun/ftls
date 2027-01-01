import Foundation
import FTLS
import Inventory
import Testing

@Test func featuresComeFromSyntax() {
    let input = #"""
        // import Pretend; @State class Fake {}
        import SwiftUI
        @MainActor struct Example<V: View>: View {
            @State var count = 0
            var body: some View {
                Button("Count \(count)") { count += 1 }
            }
            func update(_ value: any Sequence) async throws {}
        }
        """#
    let counts = SourceCounts(source: input)
    #expect(!counts.syntaxErrors)
    #expect(counts.lines == 9)
    #expect(counts.functions == 1)
    #expect(counts.imports == ["SwiftUI": 1])
    #expect(counts.features["class"] == nil)
    for key in ["@State", "@MainActor", "closure", "generic declaration", "opaque type",
                "existential", "string interpolation", "throwing function", "async function"] {
        #expect(counts.features[key] == 1)
    }
}

@Test func moduleAndIndividualResultsDiffer() throws {
    let files = [
        SourceFile(name: "a", source: "func f() -> Int32 { g() }\n"),
        SourceFile(name: "b", source: "func g() -> Int32 { 42 }"),
    ]
    let result = try ModuleInventory(module: "CrossFile", sources: files, target: .arm64(.linux))
    #expect(result.files[0].standalone.diagnostic?.file == "a")
    #expect(result.files[1].standalone.emittedBytes != nil)
    #expect(result.firstErrors.values.reduce(0, +) == 1)
    #expect(result.combined.emittedBytes != nil)
    #expect(result.counts.functions == 2)
    #expect(result.counts.lines == 2)
}

@Test func unsupportedFilesStillHaveCounts() throws {
    let files = [SourceFile(name: "ui", source: "import SwiftUI\nstruct V: View { var body: some View { Text(\"Hello\") } }")]
    let result = try ModuleInventory(module: "App", sources: files, target: .wasm)
    #expect(result.combined.diagnostic?.file == "ui")
    #expect(result.counts.features["string literal"] == 1)
    #expect(result.counts.features["opaque type"] == 1)
    #expect(SourceCounts(source: "func broken(").syntaxErrors)
    #expect(SourceCounts(source: "").lines == 0)
}

@Test func stockProjectionDoesNotIncreaseImplementationCount() throws {
    let source = #"""
        {"actions":[{"mnemonic":"FTLSCompile","arguments":["-module-name","Relay",
          "--ftls-stock-graph","plan.json","--ftls-stock-input","Facade.swift",
          "--ftls-stock-input","Backend.swift","--ftls-stock-input","Backend.swiftmodule","Relay.swift"]}]}
        """#
    let graph = try JSONDecoder().decode(ActionGraph.self, from: Data(source.utf8))
    #expect(try graph.inputs(module: "Relay", mnemonic: "FTLSCompile") == ["Relay.swift"])
}

@Test func actionInputs() throws {
    let source = """
        {"actions":[
          {"mnemonic":"SwiftCompile","arguments":["worker","@app.params","B.swift"],
           "paramFiles":[{"execPath":"app.params","arguments":["-module-name","App","generated/A.swift"]}]},
          {"mnemonic":"SwiftCompile","arguments":["worker","-module-name","Bad","@missing"]},
          {"mnemonic":"SwiftCompile","arguments":["-module-name","Twice","first.swift"]},
          {"mnemonic":"SwiftCompile","arguments":["-module-name","Twice","other.swift"]},
          {"mnemonic":"FTLSCompile","arguments":["-module-name","App","Native.swift"]}
        ]}
        """
    let graph = try JSONDecoder().decode(ActionGraph.self, from: Data(source.utf8))
    #expect(try graph.inputs(module: "App") == ["generated/A.swift", "B.swift"])
    #expect(try graph.inputs(module: "App", mnemonic: "FTLSCompile") == ["Native.swift"])
    for name in ["Missing", "Bad", "Twice"] {
        #expect(throws: ActionGraph.Problem.self) { try graph.inputs(module: name) }
    }
}

@Test func declarationProbeBoundaries() throws {
    let input = SourceFile(name: "Mixed.swift", source: """
        // ☕
        struct Box {
            static func increment(_ i: Int) -> Int { i + 1 }
            func dependent() -> Int { missing() }
        }
        struct Sample: View { var body: some View { Text("Hello") } }
        public enum Link: String {
            case fast
            public var enabled: Bool { true }
        }
        """)
    let report = try ModuleInventory(module: "App", sources: [input], target: .arm64(.linux), declarations: true)
    let items = try #require(report.files.first?.declarations)
    #expect(items.map(\.name) == ["increment", "dependent", "Sample", "Link"])
    #expect(items.map { $0.exports.count } == [1, 0, 1, 1])
    #expect(items[1].diagnostic?.line == 4)
    #expect(items[2].firstLine == 6)
    #expect(items[3].lastLine == 10)
    #expect(report.combined.diagnostic != nil)
}

@Test func transformsAreCountedByArgumentForm() {
    let report = SourceCounts(source: #"""
        // mock.map(\.x)
        let text = "sample.contains { }"
        let names = rows.filter { $0.enabled }.map(\.name)
        let visible = flags.contains(where: \.self)
        let other = values.contains(1)
        let ok = values.contains(where: { $0 > 0 })
        let next = item.flatMap({ x in x.next })
        let sizes = items.map { $0.size }
        """#)
    #expect(!report.syntaxErrors)
    #expect(report.features["closure"] == 4)
    #expect(report.features["key path"] == 2)
    for key in ["map key path", "filter trailing closure", "contains key path",
                "contains closure argument", "flatMap closure argument", "map trailing closure"] {
        #expect(report.features[key] == 1)
    }
}

@Test func inventoryUsesSelectedProfileThroughout() throws {
    let files = [SourceFile(name: "Units.swift", source: """
        func addOne(_ x: Int) -> Int { let next = x + 1; return next }
        func double(_ x: Int) -> Int { let twice = x * 2; return twice }
        """)]
    let fast = try ModuleInventory(module: "Units", sources: files, target: .arm64(.linux), declarations: true)
    let explicit = try ModuleInventory(module: "Units", sources: files, target: .arm64(.linux),
                                       declarations: true, configuration: .init(typeChecking: .explicit))
    #expect(fast.counts == explicit.counts)
    #expect(fast.combined.emittedBytes != nil && fast.files[0].standalone.emittedBytes != nil)
    #expect(fast.declarationErrors.isEmpty)
    #expect(fast.files[0].declarations?.map { $0.exports.count } == [1, 1])
    #expect(explicit.combined.diagnostic != nil && explicit.files[0].standalone.diagnostic != nil)
    #expect(explicit.firstErrors.values.reduce(0, +) == 1)
    #expect(explicit.declarationErrors.values.reduce(0, +) == 2)
    #expect(explicit.files[0].declarations?.map { $0.exports.count } == [0, 0])
}

@Test func inventoryRespectsInferenceLimit() throws {
    let files = [SourceFile(name: "Overloads.swift", source: """
        func make() -> Int { 42 }
        func make() -> Bool { true }
        func accept(_ x: Int) -> Int { x }
        func call() -> Int { accept(make()) }
        """)]
    for limit in [1, 2] {
        let report = try ModuleInventory(module: "Overloads", sources: files, target: .wasm,
                                         configuration: .init(typeChecking: .compatible, inferenceLimit: limit))
        if limit == 1 {
            #expect(report.combined.diagnostic?.message.contains("inference limit") == true)
        } else {
            #expect(report.combined.emittedBytes != nil)
        }
    }
}

@Test func traceWholeModuleToClient() throws {
    let source = #"""
        {"actions":[
          {"mnemonic":"FTLSCompile","arguments":["-module-name","Wire","--compatible","--ftls-runtime",
            "-c","-o","bin/Wire.o","-emit-module-interface-path","bin/Wire.swiftinterface",
            "--ftls-manifest","bin/Wire.json","A.swift","B.swift"],"outputIds":[1,2]},
          {"mnemonic":"SwiftCompileModuleFromInterface","arguments":["-module-name","Wire","bin/Wire.swiftinterface"],
           "inputDepSetIds":[3],"outputIds":[5]},
          {"mnemonic":"SwiftCompile","arguments":["-module-name","Client","Main.swift"],"inputDepSetIds":[6]}],
         "artifacts":[{"id":2,"pathFragmentId":4}],"pathFragments":[{"id":4,"label":"Wire.swiftinterface"}],
         "depSetOfFiles":[{"id":3,"directArtifactIds":["2"]},{"id":6,"transitiveDepSetIds":[7]},
                          {"id":"7","directArtifactIds":[5]}]}
        """#
    let report = #"""
        {"compiler":"FTLS","module":"Wire","profile":"compatible",
         "sources":[{"path":"A.swift","object":"bin/Wire.o"},{"path":"B.swift","object":"bin/Wire.o"}]}
        """#
    func check(_ json: String, _ manifest: String? = nil) throws {
        let graph = try JSONDecoder().decode(ActionGraph.self, from: Data(json.utf8))
        try graph.auditFTLS(module: "Wire", consumer: "Client", originals: ["B.swift", "A.swift"],
                            manifest: manifest.map { Data($0.utf8) })
    }
    try check(source)
    try check(source, report)
    let imported = source.replacingOccurrences(of: #""-c""#, with: #""--ftls-import","bin/Dependency.ftlsmodule","-c""#)
    let recorded = report.replacingOccurrences(of: #""sources""#, with: #""interfaces":["bin/Dependency.ftlsmodule"],"sources""#)
    try check(imported, recorded)
    #expect(throws: ActionGraph.Problem.self) {
        try check(imported.replacingOccurrences(of: "--ftls-import", with: "--ftls-mixed-import"))
    }
    #expect(throws: ActionGraph.Problem.self) { try check(imported, report) }
    #expect(throws: ActionGraph.Problem.self) { try check(source, recorded) }
    #expect(throws: ActionGraph.Problem.self) {
        try check(imported, recorded.replacingOccurrences(of: "Dependency", with: "Other"))
    }
    for (before, after) in [("A.swift", "Generated.swift"), ("Main.swift", "B.swift"),
                            ("[7]", "[6]"), ("[1,2]", "[1]"), ("--compatible", "--fast"),
                            ("bin/Wire.swiftinterface", "Generated.swift")] {
        let changed = source.replacingOccurrences(of: before, with: after)
        #expect(throws: ActionGraph.Problem.self) { try check(changed) }
    }
    for (before, after) in [("bin/Wire.o", "Other.o"), ("B.swift", "A.swift"), ("FTLS", "Swift")] {
        let changed = report.replacingOccurrences(of: before, with: after)
        #expect(throws: ActionGraph.Problem.self) { try check(source, changed) }
    }
}

@Test func traceMixedModuleToClient() throws {
    let source = #"""
        {"actions":[
          {"mnemonic":"FTLSCompile","arguments":["-module-name","Types","--compatible","--ftls-runtime",
            "-c","-o","bin/Types.o","-emit-module-interface-path","bin/Types.swiftinterface",
            "--ftls-manifest","bin/Types.json","Value.swift"],"outputIds":[1,2]},
          {"mnemonic":"SwiftMixedPrimaries","arguments":["-module-name","Types","-c",
            "-primary-file","Service.swift","Value.swift","-o","Service.o"]},
          {"mnemonic":"SwiftMixedModule","arguments":["-module-name","Types","-emit-module",
            "Value.swift","Service.swift","-o","bin/Types.swiftmodule"],"outputIds":[5]},
          {"mnemonic":"SwiftCompile","arguments":["-module-name","Client","Main.swift"],"inputDepSetIds":[6]}],
         "artifacts":[{"id":5,"pathFragmentId":4}],"pathFragments":[{"id":4,"label":"Types.swiftmodule"}],
         "depSetOfFiles":[{"id":6,"directArtifactIds":[5]}]}
        """#
    func check(_ text: String, stock: [String] = ["Service.swift"], manifest: String? = nil) throws {
        let graph = try JSONDecoder().decode(ActionGraph.self, from: Data(text.utf8))
        try graph.auditFTLS(module: "Types", consumer: "Client", originals: ["Value.swift"],
                            manifest: manifest.map { Data($0.utf8) }, stockPrimaries: stock)
    }
    try check(source)
    let mixed = source.replacingOccurrences(of: #""--ftls-runtime""#, with: #""--ftls-runtime","--ftls-mixed-import","Shared""#)
    let receipt = #"""
        {"compiler":"FTLS","module":"Types","profile":"compatible","mixedImports":["Shared"],
         "sources":[{"path":"Value.swift","object":"bin/Types.o"}]}
        """#
    try check(mixed, manifest: receipt)
    #expect(throws: ActionGraph.Problem.self) { try check(source, manifest: receipt) }
    #expect(throws: ActionGraph.Problem.self) {
        try check(mixed, manifest: receipt.replacingOccurrences(of: "Shared", with: "Missing"))
    }
    let client = #"{"mnemonic":"SwiftCompile","arguments":["-module-name","Client","Main.swift"],"inputDepSetIds":[6]}"#
    let metadata = client.replacingOccurrences(of: "SwiftCompile", with: "SwiftMixedModule")
    let primary = client.replacingOccurrences(of: "SwiftCompile", with: "SwiftMixedPrimaries")
    try check(source.replacingOccurrences(of: client, with: metadata + "," + primary))
    for invalid in [metadata, primary, primary + "," + primary,
                    primary + "," + metadata.replacingOccurrences(of: "[6]", with: "[7]")] {
        #expect(throws: ActionGraph.Problem.self) { try check(source.replacingOccurrences(of: client, with: invalid)) }
    }
    #expect(throws: ActionGraph.Problem.self) { try check(source, stock: []) }
    #expect(throws: ActionGraph.Problem.self) { try check(source, stock: ["Value.swift"]) }
    for (before, after) in [
        ("SwiftMixedPrimaries", "Other"), ("SwiftMixedModule", "SwiftCompile"),
        (#""Service.swift","Value.swift""#, #""Value.swift","Service.swift""#),
        ("Service.swift", "Missing.swift"), ("-primary-file", "-primary-filelist"),
        ("Main.swift", "Service.swift"), ("-emit-module\"", "-c\""), ("[6]", "[7]")
    ] {
        #expect(throws: ActionGraph.Problem.self) { try check(source.replacingOccurrences(of: before, with: after)) }
    }
}
