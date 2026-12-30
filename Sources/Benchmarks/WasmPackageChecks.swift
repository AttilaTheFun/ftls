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
        for text in [rules.source, edited, shifted, rules.source] {
            let input = SourceFile(name: rules.name, source: text)
            try workspace.update(input, in: "Arithmetic")
            let result = try workspace.compile()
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
}
