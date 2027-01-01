import Foundation
import FTLS

/// Feed the same two library targets to the stock compiler and to FTLS.
/// The reference build uses separate Swift modules to enforce visibility.
func verifyWasmPackage(_ root: URL, _ temp: URL) throws {
    let fixture = root.appendingPathComponent("Tests/WasmPackage")
    let dir = temp.appendingPathComponent("ScoreExample")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func source(_ name: String) throws -> SourceFile {
        .init(name: name, source: try String(contentsOf: fixture.appendingPathComponent(name), encoding: .utf8))
    }
    let rules = try source("Sources/Arithmetic/Scale.swift")
    let score = try source("Sources/GameLogic/Score.swift")
    let product = WasmPackageSession.Product(package: "wasmpackage", name: "ScoreKit", target: "GameLogic")
    let manifest = try WasmPackageSession.Manifest(source("Package.swift"), paths: [score.name, rules.name])
    let selected = try manifest.selection(package: product.package, product: product.name, kind: .library)
    guard selected.product == product else { throw Failure("wrong library product") }
    func project(_ input: SourceFile, optimize: Bool, fuel: UInt32 = 100) throws -> WasmPackageSession {
        try WasmPackageSession(product: product, targets: [
            .init("GameLogic", dependencies: ["Arithmetic"], sources: [score]),
            .init("Arithmetic", sources: [input]),
        ], configuration: .init(optimize: optimize, wasmFuel: fuel, wasmFuelPerCall: true))
    }

    let main = "import GameLogic\nfor n: Int32 in [-2, 0, 7, 31] { print(score(n)) }"
    try main.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    let node = """
    const fs = require("node:fs");
    const m = new WebAssembly.Module(fs.readFileSync(process.argv[1]));
    if (WebAssembly.Module.imports(m).length) throw Error("unresolved package import");
    const {exports: e} = new WebAssembly.Instance(m);
    if (Object.keys(e).join() !== "score") throw Error("unexpected package exports");
    for (const x of [-2,0,7,31]) console.log(e.score(x));
    """
    let edited = rules.source.replacing("* 2", with: "* 3")
    let shifted = "func extra() -> Int32 { 100 }\n" + edited
    for optimize in [false, true] {
        var workspace = try project(rules, optimize: optimize)
        var resolved = try selected.makeSession(sources: [score, rules],
            configuration: .init(optimize: optimize, wasmFuel: 100, wasmFuelPerCall: true))
        for text in [rules.source, edited, shifted, rules.source] {
            let input = SourceFile(name: rules.name, source: text)
            try workspace.update(input, in: "Arithmetic")
            try resolved.update(input, in: "Arithmetic")
            let result = try workspace.compile()
            guard try resolved.compile().bytes == result.bytes else { throw Failure("manifest graph changed linked bytes") }
            var clean = try project(input, optimize: optimize)
            guard try clean.compile().bytes == result.bytes else { throw Failure("stale linked package") }
            try Data(result.bytes).write(to: dir.appendingPathComponent("Score.wasm"))
            let actual = try run(["node", "-e", node, path("Score.wasm")])
            try text.write(toFile: path("Scale.swift"), atomically: true, encoding: .utf8)
            for (target, file) in [("Arithmetic", path("Scale.swift")),
                                   ("GameLogic", fixture.appendingPathComponent(score.name).path)] {
                try run(["swiftc", "-j", "1", "-parse-as-library", "-I", dir.path,
                         "-module-name", target, "-emit-module", "-emit-module-path", path(target + ".swiftmodule"),
                         "-emit-object", file, "-o", path(target + ".o")])
            }
            try linkNative(["swiftc", "-j", "1", "-I", dir.path, path("main.swift"),
                            path("GameLogic.o"), path("Arithmetic.o"), "-o", path("reference")])
            guard try actual == run([path("reference")]) else { throw Failure("linked Wasm package differs from Swift") }
        }
    }
    // With inlining off, score calls twice, the two scale functions and
    // adjust. A cross-module call must use the remaining fuel of its caller.
    for fuel: UInt32 in [4, 5] {
        var project = try project(rules, optimize: false, fuel: fuel)
        try Data(project.compile().bytes).write(to: dir.appendingPathComponent("Fuel.wasm"))
        let check = """
        const m = new WebAssembly.Module(require('node:fs').readFileSync(process.argv[1]));
        const {exports: e} = new WebAssembly.Instance(m);
        for (let i = 0; i < 2; ++i) {
          let result;
          try { result = e.score(2) }
          catch (error) { if (!(error instanceof WebAssembly.RuntimeError)) throw error }
          if (result !== \(fuel == 4 ? "undefined" : "5")) throw Error("package fuel mismatch");
        }
        """
        try run(["node", "-e", check, path("Fuel.wasm")])
    }
    print("Wasm package imports, edits and restoration matched stock Swift")
    try verifyPackageView(dir)
    try verifyCommandOutput(dir)
    try verifyCommandInput(dir)
    try verifyCopiedProducts(root, dir)
}

/// Exercise the guest as an FTV3 host. State crosses a successful rebuild
/// through the host, and a failed edit leaves the current instance usable.
private func verifyPackageView(_ directory: URL) throws {
    let product = WasmPackageSession.Product(package: "demo", name: "Counter", target: "Screen", kind: .snapshotView)
    let entry = SourceFile(name: "Sources/Screen/App.swift", source:
        "import SwiftUI\n@main struct Demo: App { var body: some Scene { WindowGroup { Counter() } } }")
    let view = SourceFile(name: "Sources/Screen/View.swift", source: #"""
        import SwiftUI
        import Steps
        struct Counter: View {
            @State private var n = 0
            var body: some View {
                VStack {
                    Text("Count \(n)")
                    Button("Next") { n = step(n) }
                }
            }
        }
        """#)
    func rule(_ delta: String) -> SourceFile {
        SourceFile(name: "Sources/Steps/Step.swift", source: """
            public func step(_ n: Int) -> Int {
                n + \(delta)
            }
            """)
    }
    func session(_ delta: String, fuel: UInt32? = nil) throws -> WasmPackageSession {
        try WasmPackageSession(product: product, targets: [
            .init("Steps", sources: [rule(delta)]),
            .init("Screen", dependencies: ["Steps"], sources: [entry, view]),
        ], configuration: .init(wasmFuel: fuel))
    }
    var compiler = try session("1")
    let first = try compiler.compile()
    try compiler.update(rule("3"), in: "Steps")
    let edited = try compiler.compile()
    try compiler.update(rule("missing"), in: "Steps")
    do {
        _ = try compiler.compile()
        throw Failure("invalid snapshot helper compiled")
    } catch let issue as CompilerDiagnostic {
        guard issue.file == rule("").name, issue.line == 2, issue.column == 9 else { throw issue }
    }
    var clean = try session("3")
    let fresh = try clean.compile()
    guard compiler.lastSuccessfulBuild?.bytes == edited.bytes, edited.bytes == fresh.bytes else {
        throw Failure("expected last successful snapshot after invalid edit")
    }
    var limited = try session("1", fuel: 2)
    var enough = try session("1", fuel: 3)
    // A fresh editor session rechecks the new selection. A UI-only
    // edit keeps the library. Inserting a function moves its call slot.
    let digests = try WasmPackageSession.ToolchainDigests(
        compiler: Array(repeating: 1, count: 32), runtime: Array(repeating: 2, count: 32))
    let pick = try WasmPackageSession.Selection(product: product, targets: [
        .init(name: "Steps", paths: [rule("1").name]),
        .init(name: "Screen", dependencies: ["Steps"], paths: [entry.name, view.name]),
    ])
    let revised = SourceFile(name: view.name, source: view.source.replacingOccurrences(of: "Next", with: "Add"))
    let shifted = SourceFile(name: rule("3").name, source: "public func early() -> Int { 17 }\n" + rule("3").source)
    func candidate(_ library: SourceFile, _ page: SourceFile, _ previous: WasmPackageSession.Build?,
                   _ hits: [String]) throws -> WasmPackageSession.Build {
        let files = [library, page, entry]
        var warm = try pick.makeSession(sources: files, toolchain: digests, reusing: previous?.dependencies)
        var cold = try pick.makeSession(sources: files)
        let result = try warm.compile()
        guard result.dependencies != nil, result.reusedDependencies == hits, result.bytes == (try cold.compile()).bytes
        else { throw Failure("incorrect snapshot dependency reuse") }
        return result
    }
    let initial = try candidate(rule("1"), view, nil, [])
    let ui = try candidate(rule("1"), revised, initial, ["Steps"])
    let body = try candidate(rule("3"), revised, ui, [])
    let moved = try candidate(shifted, revised, body, [])
    let back = try candidate(rule("1"), view, initial, ["Steps"])
    guard back.bytes == first.bytes else { throw Failure("failed to restore the original guest") }
    let builds = try [first, edited, fresh, limited.compile(), enough.compile(), ui, body, moved, back]
    var files: [String] = []
    for (index, build) in builds.enumerated() {
        let file = directory.appendingPathComponent("View\(index).wasm")
        try Data(build.bytes).write(to: file)
        files.append(file.path)
    }
    let node = """
    const fs = require("node:fs"), assert = require("node:assert/strict");
    function load(index, initial=0) {
      const module = new WebAssembly.Module(fs.readFileSync(process.argv[index]));
      assert.deepEqual(WebAssembly.Module.imports(module), []);
      const g = new WebAssembly.Instance(module).exports;
      assert.deepEqual(Object.keys(g), ["memory","ftls_plan3","ftls_action3_0"]);
      const b = Buffer.from(g.memory.buffer);
      assert.equal(b.length, 65536);
      assert.equal(b.toString("utf8",0,4), "FTS3");
      b.writeBigUInt64LE(BigInt(initial),8192);
      b.writeBigUInt64LE(BigInt(initial),8448);
      function render(expected) {
        const n = g.ftls_plan3();
        assert.equal(b.readUInt32LE(16384),0x33565446);
        assert.equal(b.readUInt32LE(16392),n);
        let p=16400, counts=[];
        for (let i=0; i<b.readUInt16LE(16390); ++i) {
          if (b[p]===8) counts.push(Number(b.readBigUInt64LE(p+12)));
          p+=12+b[p+1]*8+b.readUInt16LE(p+2);
        }
        assert.equal(p,16384+n);
        assert.deepEqual(counts,[expected]);
      }
      function tap() {
        const old = b.readBigUInt64LE(8192);
        assert.equal(g.ftls_action3_0(),1);
        assert.equal(b.readBigUInt64LE(8192),old);
        b.copy(b,8192,8448,8456);
        return Number(b.readBigUInt64LE(8192));
      }
      return {render,tap};
    }
    let v = load(1);
    v.render(0);
    assert.equal(v.tap(),1); v.render(1);
    const retained = v.tap(); v.render(2);
    v = load(2,retained); v.render(2);
    assert.equal(v.tap(),5); v.render(5);
    assert.equal(v.tap(),8); v.render(8);
    v = load(3); v.render(0);
    assert.equal(v.tap(),3); v.render(3);
    assert.throws(load(4).tap,WebAssembly.RuntimeError);
    v = load(5);
    assert.equal(v.tap(),1); assert.equal(v.tap(),2);
    v = load(6,8); v.render(8);
    assert.equal(v.tap(),9);
    v = load(7,9); v.render(9);
    assert.equal(v.tap(),12);
    v = load(8,12); v.render(12);
    assert.equal(v.tap(),15);
    v = load(9,15); v.render(15);
    assert.equal(v.tap(),16);
    """
    try run(["node", "-e", node] + files)
    print("Snapshot library edits preserved state and shared the action fuel budget")
}
