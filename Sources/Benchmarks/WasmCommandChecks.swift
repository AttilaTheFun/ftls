import Foundation
import FTLS

/// Link an actual two-target main.swift, then compare all output bytes
/// with the stock executable through a short-writing WASI host.
func verifyCommandOutput(_ directory: URL) throws {
    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }
    let main = SourceFile(name: "Sources/Run/main.swift", source: #"""
        import Scores
        print("scores: 🌊\n")
        print(#"raw \n "quoted" and 🦊"#)
        print("""
            multiple \
            continued

              lines 🐚
            """)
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
        ("limit", "print(\"\"\"\n    " + String(repeating: "x", count: 65_503) + "\n    \"\"\")"),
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

/// Compare stdin and stdout as bytes. Include invalid sequences split
/// across reads and make the host return less than a full ciovec.
func verifyCommandInput(_ directory: URL) throws {
    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }
    let program = #"""
        print("ready")
        if let name = readLine() {
            print("[" + name + "]" + name)
        } else { print("no line") }
        if let other = readLine() { print(other) } else { print("done") }
        """#
    try program.write(to: url("main.swift"), atomically: true, encoding: .utf8)
    try linkNative(["swiftc", "-j", "1", url("main.swift").path, "-o", url("read").path])
    var offsets = [String: Int]()
    let quiet = "if let x = readLine() {}"
    for (name, source) in [
        ("echo", program), ("onlyRead", quiet),
        ("scan", quiet), ("decode", quiet), ("enough", quiet),
        ("line", "if let x = readLine() { print(x) }"),
        ("count", "if let x = readLine() { print(1) }\nif let y = readLine() { print(2) }"),
        ("repeat", "if let x = readLine() { print(x + x) }"),
    ] {
        let file = SourceFile(name: "main.swift", source: source)
        var session = try WasmPackageSession(product: .init(package: "p", name: "Tool", target: "Tool", kind: .command),
                                             targets: [.init("Tool", sources: [file])],
                                             configuration: .init(wasmFuel: ["scan": 32, "decode": 80, "enough": 130][name]))
        let image = try session.compile()
        offsets[name] = image.commandStatusOffset
        try Data(image.bytes).write(to: url(name + ".wasm"))
    }
    let host = #"""
    const assert = require("node:assert/strict");
    const fs = require("node:fs");
    const root = process.argv[1] + "/";
    const offsets = new Map(), declared = JSON.parse(process.argv[2]);
    function load(name) {
        const m = new WebAssembly.Module(fs.readFileSync(root + name + ".wasm"));
        assert(Number.isInteger(declared[name]));
        offsets.set(m,declared[name]);
        return m;
    }
    const echo = load("echo"), count = load("count"), repeated = load("repeat");
    assert.deepEqual(WebAssembly.Module.imports(echo).map(i => [i.module,i.name]), [
        ["wasi_snapshot_preview1","fd_write"], ["wasi_snapshot_preview1","fd_read"]
    ]);
    function run(mod, input, limit = 4096, failure) {
        const output = [];
        let cursor = 0, eof = false;
        const guest = new WebAssembly.Instance(mod, {wasi_snapshot_preview1:{
            fd_read(fd, ptr, n, out) {
                assert.equal(fd,0);
                assert.equal(n,1);
                assert(!eof);
                const b = new DataView(guest.memory.buffer);
                const p = b.getUint32(ptr,true), size = b.getUint32(ptr+4,true);
                assert.equal(size,Math.max(1,Math.min(4096,196608-cursor)));
                if (mod === echo && cursor === 0) assert.equal(Buffer.concat(output).toString(),"ready\n");
                if (limit === "error") return 5;
                if (limit === "again") guest._start();
                if (limit === "missing") return 0;
                const amount = limit === -1 ? 0 : Math.min(limit,size,input.length-cursor);
                new Uint8Array(b.buffer,p,amount).set(input.subarray(cursor,cursor+amount));
                b.setUint32(out,limit === -1 ? size+1 : amount,true);
                cursor += amount;
                eof = amount === 0;
                return 0;
            },
            fd_write(fd, ptr, n, out) {
                assert.equal(fd,1);
                assert.equal(n,1);
                const b = new DataView(guest.memory.buffer);
                const p = b.getUint32(ptr,true), size = b.getUint32(ptr+4,true);
                assert(size > 0);
                const amount = Math.min(257,size);
                output.push(Buffer.from(b.buffer.slice(p,p+amount)));
                b.setUint32(out,amount,true);
                return 0;
            }
        }}).exports;
        assert.equal(guest.memory.buffer.byteLength,14*65536);
        assert.throws(() => guest.memory.grow(1),RangeError);
        const hint = () => new Uint8Array(guest.memory.buffer)[offsets.get(mod)];
        assert.equal(hint(),0);
        if (failure === undefined) guest._start();
        else {
            assert.throws(guest._start,WebAssembly.RuntimeError);
            assert.equal(hint(),failure);
        }
        assert.throws(guest._start,WebAssembly.RuntimeError);
        assert.equal(hint(),0);
        const result = Buffer.concat(output);
        assert(result.length <= 65504);
        return result;
    }
    const onlyRead = load("onlyRead");
    assert.deepEqual(WebAssembly.Module.imports(onlyRead), [
        {module:"wasi_snapshot_preview1",name:"fd_read",kind:"function"}
    ]);
    assert.equal(run(onlyRead,Buffer.from("Ada\n")).length,0);
    run(onlyRead,Buffer.from("x"),"error",0);
    for (const bytes of [
        "", "\n", "\n\n", "\r\n", "\r", "Ada\r\nBob\n", "Bye\nend\r", "🍐\0a\ne\u0301",
        [0xc2,0x0a,0x80], [0xe1,0x80], [0xed,0xa0,0x80], [0xf0,0x90,0x80,0x0a,0x61],
        [0xe0,0x9f,0x80,0xff,0xf4,0x90,0x80,0x80], "y".repeat(4095) + "😀\r\nx"
    ]) {
        const input = Buffer.from(bytes);
        const stock = require("node:child_process").execFileSync(root+"read", [], {input});
        for (const size of [1,3,4096]) assert.deepEqual(run(echo,input,size),stock);
    }
    for (const bad of ["again","error","missing",-1])
        run(echo,Buffer.from("x"),bad,0);
    const full = Buffer.alloc(196608,65);
    assert.equal(run(count,full,3071).toString(),"1\n");
    assert.equal(run(count,Buffer.concat([full,Buffer.from("x")]),3071,1).length,0);
    full[196607] = 10;
    assert.equal(run(count,full).toString(),"1\n");
    // First line ends at the limit. No request for the next byte until
    // a second readLine. Also stop after a short line in a huge stream.
    const pair = Buffer.concat([full,Buffer.from("x")]);
    assert.equal(run(onlyRead,pair,3071).length,0);
    assert.equal(run(count,pair,3071,1).toString(),"1\n");
    pair[1] = 10;
    assert.equal(run(onlyRead,pair).length,0);
    // One unit per read, one per scanned byte or EOF and one per scalar.
    run(load("scan"),Buffer.alloc(64,65),1,0);
    run(load("decode"),Buffer.alloc(64,65),1,0);
    run(load("enough"),Buffer.alloc(64,65),1);
    assert.equal(run(count,Buffer.alloc(196608,255)).toString(),"1\n");
    const line = load("line");
    const exact = Buffer.concat([Buffer.alloc(65503,65),Buffer.from("\n")]);
    assert.deepEqual(run(line,exact),exact);
    assert.equal(run(line,Buffer.alloc(65504,65),4096,2).length,0);
    assert.equal(run(line,Buffer.alloc(21835,255),4096,2).length,0);
    assert.equal(run(repeated,Buffer.alloc(32751,65)).length,65503);
    assert.equal(run(repeated,Buffer.alloc(32752,65),4096,2).length,0);
    assert.equal(run(echo,Buffer.alloc(40000,65),4096,2).toString(),"ready\n");
    """#
    let addresses = String(decoding: try JSONEncoder().encode(offsets), as: UTF8.self)
    try run(["node", "-e", host, directory.path, addresses])
    print("Command input matched native Swift, including split UTF-8, CRLF and EOF")
}
