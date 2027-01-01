import Foundation
import FTLS

/// Link an actual two-target main.swift, then compare all output bytes
/// with the stock executable through a short-writing WASI host.
func verifyCommandOutput(_ directory: URL) throws {
    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }
    let main = SourceFile(name: "Sources/Run/main.swift", source: #"""
        import Scores
        print("scores: 🌊\n")
        print(score(-5))
        print(double(3))
        print(0)
        print(-2147483648)
        print(2147483647)
        print("\u{65}\u{301}\0")
        """#)
    let helper = SourceFile(name: "Sources/Run/Helper.swift", source: "func double(_ n: Int) -> Int { n * 2 }")
    let rule = SourceFile(name: "Sources/Scores/Rules.swift", source: "public func score(_ n: Int) -> Int { n * 3 + 1 }")
    let manifest = SourceFile(name: "Package.swift", source: """
        // swift-tools-version: 6.2
        import PackageDescription
        let package = Package(name: "Board",
            products: [.executable(name: "Report", targets: ["Run"])],
            targets: [.executableTarget(name: "Run", dependencies: ["Scores"]), .target(name: "Scores")])
        """)
    let project = try WasmPackageSession.Manifest(manifest, paths: [main.name, rule.name, helper.name])
    let selected = try project.selection(package: "demo", product: "Report", kind: .command)
    for file in [main, helper, rule] {
        try file.source.write(to: url(String(file.name.split(separator: "/").last!)), atomically: true, encoding: .utf8)
    }
    try run(["swiftc", "-j", "1", "-parse-as-library", "-module-name", "Scores",
             "-emit-module", "-emit-module-path", url("Scores.swiftmodule").path, "-emit-object",
             url("Rules.swift").path, "-o", url("Scores.o").path])
    try linkNative(["swiftc", "-j", "1", "-I", directory.path, url("main.swift").path, url("Helper.swift").path,
                    url("Scores.o").path, "-o", url("native-command").path])
    let host = #"""
    const assert = require("node:assert/strict");
    const m = new WebAssembly.Module(require("node:fs").readFileSync(process.argv[1]));
    const expected = require("node:child_process").execFileSync(process.argv[2]);
    if (process.argv[3] === "silent") {
        assert.deepEqual(WebAssembly.Module.imports(m),[]);
        const guest = new WebAssembly.Instance(m).exports;
        guest._start();
        assert.equal(expected.length,0);
        assert.throws(guest._start,WebAssembly.RuntimeError);
        process.exit(0);
    }
    assert.deepEqual(WebAssembly.Module.imports(m), [
        {module:"wasi_snapshot_preview1", name:"fd_write", kind:"function"}
    ]);
    assert.deepEqual(WebAssembly.Module.exports(m).map(v => v.name), ["memory","_start"]);
    const atLimit = process.argv[3] === "limit";
    if (atLimit) assert.equal(expected.length,65504);
    for (const cap of atLimit ? [257,65536] : [1,3,65536,"error","zero","long","nested"]) {
        let output = [], count = 0;
        function write(fd, ptr, n, written) {
            assert.equal(fd,1);
            assert.equal(n,1);
            assert.equal(guest.memory.buffer.byteLength,65536);
            const view = new DataView(guest.memory.buffer);
            const start = view.getUint32(ptr,true), length = view.getUint32(ptr+4,true);
            assert(length > 0 && start >= 20 && start+length <= 65536);
            assert(++count <= 65504);
            if (cap === "error") return 1;
            if (cap === "nested") guest._start();
            const actual = cap === "long" ? length+1 : cap === "zero" ? 0 : Math.min(cap,length);
            view.setUint32(written,actual,true);
            if (actual <= length) output.push(Buffer.from(new Uint8Array(view.buffer,start,actual)));
            return 0;
        }
        const guest = new WebAssembly.Instance(m, {wasi_snapshot_preview1:{fd_write:write}}).exports;
        assert.throws(() => guest.memory.grow(1),RangeError);
        if (process.argv[3] === "empty") {
            assert.throws(guest._start,WebAssembly.RuntimeError);
            assert.equal(count,0);
        } else if (typeof cap === "number") {
            guest._start();
            assert.deepEqual(Buffer.concat(output),expected);
        } else {
            assert.throws(guest._start,WebAssembly.RuntimeError);
            assert.equal(count,1);
        }
        assert.throws(guest._start,WebAssembly.RuntimeError);
    }
    """#
    for (optimize, fuel) in [(false, 100), (true, 100), (true, 0)] {
        var command = try selected.makeSession(sources: [main, rule, helper],
                                               configuration: .init(optimize: optimize, wasmFuel: UInt32(fuel)))
        let result = try command.compile()
        try Data(result.bytes).write(to: url("command.wasm"))
        try run(["node", "-e", host, url("command.wasm").path, url("native-command").path,
                 fuel == 0 ? "empty" : "run"])
    }
    for (mode, source) in [
        ("silent", "public func only() -> Int { 0 }"),
        ("limit", "print(\"" + String(repeating: "x", count: 65_503) + "\")"),
    ] {
        try source.write(to: url("main.swift"), atomically: true, encoding: .utf8)
        try linkNative(["swiftc", "-j", "1", url("main.swift").path, "-o", url("native-command").path])
        let entry = SourceFile(name: main.name, source: source)
        var command = try selected.makeSession(sources: [entry, rule, helper])
        try Data(command.compile().bytes).write(to: url("edge.wasm"))
        try run(["node", "-e", host, url("edge.wasm").path, url("native-command").path, mode])
    }
    print("Command stdout matched native Swift with full and partial writes")
}
