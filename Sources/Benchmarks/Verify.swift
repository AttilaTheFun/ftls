import Foundation
import FTLS

/// Only the test oracle invokes swiftc. FTLS consumes the same files in memory.
func verify(_ root: URL, _ temp: URL, driver: String?, nativeOnly: Bool) throws {
    if !nativeOnly { try verifyWasmPackage(root, temp) }
    if !nativeOnly { try verifySnapshotActions(temp) }
    try verifyIntegerOperations(temp, nativeOnly: nativeOnly)
    try verifyLinks(temp, driver)
    try verifyProofs(root.appendingPathComponent("Tests/Proofs"), temp, driver)
    let examples = root.appendingPathComponent("Examples")
    let urls = try FileManager.default.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
    let files = try urls.map { SourceFile(name: $0.lastPathComponent, source: try String(contentsOf: $0, encoding: .utf8)) }
    let probes = ["fibonacci(20)", "factorial(10)", "primeCount(1000)", "mandelbrot(64)",
                  "combination(5)", "shortCircuit(0) ? 1 : 0", "Int32(blend(4, 8))", "rotateCounter(255)"]
    let oracle = temp.appendingPathComponent("main.swift")
    let values = probes.map { "print(\($0))" }.joined(separator: "\n")
    let calls = probes.map { "checksum += Int(\($0))" }.joined(separator: "\n")
    let timed = """
    \(values)
    var checksum = 0
    let start = ContinuousClock.now
    for _ in 0..<100 {
        \(calls)
    }
    let elapsed = start.duration(to: .now).components
    print(checksum)
    print((Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15) / 100)
    """
    try timed.write(to: oracle, atomically: true, encoding: .utf8)
    let reference = temp.appendingPathComponent("reference").path
    var expected = ""
    for mode in ["-Onone", "-O"] {
        try linkNative(["swiftc", mode] + urls.map(\.path) + [oracle.path, "-o", reference])
        var results = try run([reference]).components(separatedBy: "\n")
        guard results.count == probes.count + 2 else { throw Failure("invalid reference output") }
        let time = results.removeLast()
        let checksum = results.removeLast()
        let total = results.compactMap(Int.init).reduce(0, +)
        let output = results.joined(separator: "\n")
        guard checksum == String(total * 100), expected.isEmpty || expected == output else {
            throw Failure("Swift reference results differ")
        }
        expected = output
        print("swiftc \(mode) execution_ms=\(time)")
    }
    if let platform = hostPlatform {
        if let driver {
            try verifyNativeDriver(temp, driver, platform)
            try verifySwiftSymbols(temp, driver)
            try verifyNativeStrings(root, temp, driver)
            try verifyNativeArrays(root, temp, driver)
        }
        try verifyARM64(root, temp, platform, files: files, expected: expected, driver: driver, paths: urls)
    } else if nativeOnly { throw Failure("--native-only requires an ARM64 Linux or macOS host") }
    if nativeOnly { return }
    let wasm = temp.appendingPathComponent("Examples.wasm")
    // Node supplies the independent WebAssembly validator, engine and timer.
    let host = """
    const bytes = require('fs').readFileSync(process.argv[1]);
    if (!WebAssembly.validate(bytes)) throw Error('invalid module');
    const {exports: e} = new WebAssembly.Instance(new WebAssembly.Module(bytes));
    const results = () => [e.fibonacci(20), e.factorial(10), e.primeCount(1000),
        e.mandelbrot(64), e.combination(5), e.shortCircuit(0), e.blend(4,8), e.rotateCounter(255)];
    console.log(results().join('\\n'));
    const start = performance.now();
    for (let i=0; i<100; ++i) results();
    console.log((performance.now()-start)/100);
    """
    for optimize in [false, true] {
        let compiler = Compiler(configuration: .init(optimize: optimize))
        let artifact = try compiler.compile(sources: files)
        try Data(artifact.bytes).write(to: wasm)
        if available("wasm-validate") { try run(["wasm-validate", wasm.path]) }
        var output = try run(["node", "-e", host, wasm.path]).components(separatedBy: "\n")
        let time = output.removeLast()
        guard output.joined(separator: "\n") == expected else {
            throw Failure("Swift \(expected), Wasm \(output)")
        }
        print("examples optimize=\(optimize) bytes=\(artifact.bytes.count) execution_ms=\(time) results=\(output)")
        if optimize, let driver {
            let cli = temp.appendingPathComponent("CLI.wasm")
            try run([driver] + urls.map(\.path) + ["-o", cli.path])
            guard try Data(contentsOf: cli) == Data(artifact.bytes) else { throw Failure("CLI output differs") }
            try run([driver, "-j", "4"] + urls.map(\.path) + ["-o", cli.path])
            guard try Data(contentsOf: cli) == Data(artifact.bytes) else { throw Failure("parallel CLI output differs") }
            try serverCheck(driver)
        }
    }
    try arithmeticChecks(temp)
    try verifyWasmFuel(temp, driver: driver)
}

private func serverCheck(_ driver: String) throws {
    let deep = Array(repeating: "1", count: 1500).joined(separator: " + ")
    let requests = """
    {"id":"a","sources":{"A":"func f() -> Int32 { g() }","B":"func g() -> Int32 { 1 }"}}
    {"id":"b","sources":{"B":"func g() -> Int32 { 2 }"}}
    {"id":"c","remove":["B"]}
    broken
    {"id":"deep","reset":true,"sources":{"A":"func f() -> Int32 { \(deep) }"}}
    {"id":"d","reset":true,"sources":{"B":"func h() -> Int32 { 3 }"}}
    """
    struct Reply: Decodable {
        let id: String?
        let metrics: Metrics?
        let wasm: Data?
        let diagnostic: CompilerDiagnostic?
        let error: String?
    }
    let replies = try run([driver, "--server"], input: requests + "\n").split(separator: "\n").map {
        try JSONDecoder().decode(Reply.self, from: Data($0.utf8))
    }
    guard replies.count == 6, replies[0].metrics?.filesParsed == 2,
          replies[1].metrics?.filesParsed == 1, replies[0].wasm != replies[1].wasm,
          replies[2].diagnostic?.file == "A", replies[3].error != nil,
          replies[4].diagnostic?.message.contains("exceeds 64") == true,
          replies[5].id == "d", replies[5].metrics?.functions == 1 else {
        throw Failure("server did not invalidate or recover")
    }
    print("CLI and streaming session passed")
}

let integerProbeOperations = ["+", "-", "*", "/", "%", "&+", "&-", "&*", "choose", "guarded", "scale", "selectedCall", "multiplyAssign"]

func integerProbeDefinition(_ name: String, _ type: String, _ op: String) -> String {
    let signature = "func \(name)(_ a: \(type), _ b: \(type)) -> \(type)"
    let code: String
    switch op {
    case "multiplyAssign": code = "var x: \(type) = a; x *= b; return x"
    case "choose": code = "var x: \(type) = a; if a > b { x = a &+ b }; return x"
    case "selectedCall":
        // Both candidate values are live over a short-circuit condition
        // containing a call. The call must never run for a zero divisor.
        return """
        func test\(name)(_ n: \(type)) -> Bool { 1 / n > 0 }
        \(signature) { var x: \(type) = a; if b != 0 && test\(name)(b) { x = a &+ b }; return x }

        """
    case "scale": code = "a &* 33 &- 11 &+ 17"
    case "guarded": code = "var x: \(type) = a; if a < b { x = a + 1 }; return x"
    default: code = "a \(op) b"
    }
    return "\(signature) { \(code) }\n"
}

/// BigInt supplies an exact oracle for integer wrapping and overflow, even for UInt64.
private func arithmeticChecks(_ temp: URL) throws {
    var source = """
    func both(_ n: Int32) -> Bool { n != 0 && 1 / n > 0 }
    func folded() -> Int8 { 127 &+ 1 }
    func negate(_ n: Int64) -> Int64 { -n }
    func minimum() -> Int64 { -9223372036854775808 }
    func biggest() -> UInt64 { 18446744073709551615 }
    func precedence() -> Int32 { 8 - 2 * 3 }
    func choose(_ x: Bool) -> Int32 { if x { return 1 } else { return 2 } }
    func empty() {}
    func useVoid() { empty() }
    func shadow(_ x: Int32) -> Int32 {
        var result: Int32 = x
        if x < 0 { let x: Int32 = 7; result = x }
        return result
    }

    """
    for width in [8,16,32,64] {
        for prefix in ["Int", "UInt"] {
            let type = "\(prefix)\(width)"
            for (i, op) in integerProbeOperations.enumerated() {
                source += integerProbeDefinition("op\(type)_\(i)", type, op)
            }
        }
    }
    let host = """
    const bytes = require('fs').readFileSync(process.argv[1]);
    const e = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
    const assert = require('assert').strict;
    assert.equal(e.both(0),0);
    assert.equal(e.folded(),-128);
    assert.equal(e.minimum(),-(1n<<63n));
    assert.equal(e.biggest(),-1n);
    assert.equal(e.negate(12n),-12n);
    assert.throws(()=>e.negate(e.minimum()),WebAssembly.RuntimeError);
    assert.equal(e.precedence(),2);
    assert.equal(e.choose(0),2);
    assert.equal(e.choose(1),1);
    assert.equal(e.shadow(-1),7);
    assert.equal(e.shadow(2),2);
    e.useVoid();
    let cases = 0;
    for (const width of [8,16,32,64]) for (const signed of [true,false]) {
        const limit = 1n << BigInt(width - Number(signed));
        const min = signed ? -limit : 0n, max = limit - 1n;
        const values = [min,min+1n,0n,1n,2n,max/2n,max-1n,max];
        if (signed) values.push(-2n,-1n);
        const arg = width === 64 ? x=>x : Number;
        const wrap = signed ? BigInt.asIntN : BigInt.asUintN;
        for (const a of values) for (const b of values) for (let i=0;i<\(integerProbeOperations.count);i++) {
            const name = 'op'+(signed?'':'U')+'Int'+width+'_'+i;
            const call = () => e[name](arg(a),arg(b));
            const v = [a+b,a-b,a*b,b?a/b:0n,b?a%b:0n,a+b,a-b,a*b,a>b?a+b:a,a<b?a+1n:a,a*33n-11n+17n,b===1n?a+b:a,a*b][i];
            const invalid = (i===3||i===4) && (!b || (signed && a===min && b===-1n));
            if (invalid || ((i<5 || i===12) && (v<min || v>max))) assert.throws(call,WebAssembly.RuntimeError,name);
            else assert.equal(BigInt(call()),BigInt.asIntN(Math.max(width,32),wrap(width,v)),name);
            cases++;
        }
    }
    console.log(cases);
    """
    let file = temp.appendingPathComponent("Arithmetic.wasm")
    for optimize in [true, false] {
        let bytes = try Compiler(configuration: .init(optimize: optimize)).compile(source)
        try Data(bytes).write(to: file)
        let count = try run(["node", "-e", host, file.path])
        print("integer cases=\(count) optimize=\(optimize)")
    }
}

private func verifyProofs(_ directory: URL, _ temp: URL, _ driver: String?) throws {
    let good = directory.appendingPathComponent("Channels.swift")
    let bad = directory.appendingPathComponent("Overflow.swift")
    try run(["swiftc", "-typecheck", good.path, bad.path])
    guard let driver else { return }
    let code = try String(contentsOf: good, encoding: .utf8)
    let invalid = try String(contentsOf: bad, encoding: .utf8)
    let output = temp.appendingPathComponent("Channels.wasm")
    try run([driver, "--prove", good.path, "-o", output.path])
    let expected = try Compiler().compile(code)
    guard try Data(contentsOf: output) == Data(expected) else { throw Failure("proofs changed code") }
    let policy = temp.appendingPathComponent("Reviewed.ftls")
    try """
        prove clampChannel(x: Int32 *) -> Int32 0...255
        case clampChannel(x: Int32 -2147483648...-1) -> Int32 0...0
        case clampChannel(x: Int32 0...255) -> Int32 == x
        case clampChannel(x: Int32 256...2147483647) -> Int32 255...255
        prove brighten(x: Int32 0...255, amount: Int32 0...255) -> Int32 0...255
        prove fromSensor(x: Int32 *) -> Int32 0...255
        """.write(to: policy, atomically: true, encoding: .utf8)
    let plain = code.split(separator: "\n").filter { !$0.hasPrefix("//") }.joined(separator: "\n")
    try run([driver, "--proof-policy", policy.path, "-", "-o", output.path], input: plain)
    guard try Data(contentsOf: output) == Data(expected) else { throw Failure("policy changed code") }
    let typo = code.replacingOccurrences(of: "// ftls:prove brighten", with: "/// ftls:prove brighten")
    let inputs = try [code, invalid, code, typo, code].map { text in
        String(decoding: try JSONEncoder().encode(["sources": ["Test.swift": text]]), as: UTF8.self)
    }.joined(separator: "\n")
    struct Reply: Decodable {
        let diagnostic: CompilerDiagnostic?
        let wasm: Data?
        let metrics: Metrics?
    }
    let replies = try run([driver, "--server", "--prove"], input: inputs + "\n")
        .split(separator: "\n").map { try JSONDecoder().decode(Reply.self, from: Data($0.utf8)) }
    guard replies.count == 5, replies[0].metrics?.pluginChecks == 3, replies[0].wasm == Data(expected),
          replies[1].diagnostic?.message.contains("overflow") == true, replies[1].wasm == nil,
          replies[2].wasm == Data(expected), replies[3].wasm == nil,
          replies[3].diagnostic?.message.contains("expected // ftls:prove") == true,
          replies[4].wasm == Data(expected) else { throw Failure("invalid proof session") }
    print("Range contracts, ordinary Swift type checking and server recovery passed")
}

private func verifyWasmFuel(_ temp: URL, driver: String?) throws {
    let source = """
        func step(_ x: Int32) -> Int32 { x + 1 }
        func loop(_ x: Int32) -> Int32 {
            var i: Int32 = 0
            while i < x { i += 1 }
            return i
        }
        func nested(_ x: Int32) -> Int32 {
            if x == 0 { return x }
            return nested(x - 1)
        }
        """
    let file = temp.appendingPathComponent("Fuel.swift")
    try source.write(to: file, atomically: true, encoding: .utf8)
    let test = """
        const assert = require("node:assert/strict");
        const fs = require("node:fs");
        const load = i => new WebAssembly.Instance(new WebAssembly.Module(fs.readFileSync(process.argv[i]))).exports;
        const trap = f => assert.throws(f, WebAssembly.RuntimeError);
        trap(() => load(1).step(1));
        const e = load(2);
        assert.equal(e.step(1), 2);
        assert.equal(e.loop(2), 2); // function entry + three loop headers
        trap(() => e.step(1));
        trap(() => e.loop(0));
        assert.equal(load(2).nested(4), 0);
        trap(() => load(2).nested(5));
        trap(() => load(2).loop(4));
        assert.equal(load(3).step(1), 2);
        """
    for optimize in [false, true] {
        var paths: [String] = []
        for limit in [UInt32(0), 5, .max] {
            let compiler = Compiler(configuration: .init(optimize: optimize, wasmFuel: limit))
            let bytes = try compiler.compile(source)
            let url = temp.appendingPathComponent("fuel-\(limit).wasm")
            try Data(bytes).write(to: url)
            paths.append(url.path)
            if let driver, optimize {
                let output = temp.appendingPathComponent("fuel-cli.wasm")
                try run([driver, "--wasm-fuel", String(limit), file.path, "-o", output.path])
                guard try Data(contentsOf: output) == Data(bytes) else { throw Failure("CLI fuel output differs") }
            }
        }
        try run(["node", "-e", test] + paths)
    }
    print("Wasm instance limits passed for loops, calls and recursion")
}


/// Execute the native compiler's snapshot guests in CI without a browser.
/// A failed 3.5 or 3.6 action must leave the entire page, including scratch, alone.
private func verifySnapshotActions(_ temp: URL) throws {
    func guest(_ statements: String, fuel: UInt32, state: String = "") throws -> String {
        let source = #"""
            import SwiftUI
            import Isomer
            import Observation

            struct Entry: Identifiable {
                let id: Int
                var points: Int
            }
            struct Standings: View {
                @State private var round = 0
                @State private var results: [Entry] = []
                \#(state)
                var body: some View {
                    VStack {
                        Text("Round \(round)")
                        ForEach(results) { row in Text("Points \(row.points)") }
                        Button("Next") { advance() }
                    }
                }
                private func advance() { \#(statements) }
            }
            """#
        let compiler = Compiler.snapshotView(configuration: .init(wasmFuel: fuel))
        let path = temp.appendingPathComponent(UUID().uuidString + ".wasm")
        try Data(compiler.compile(source)).write(to: path)
        return path.path
    }
    // Run the same helper twice per action, then use the committed bank
    // as the next input. The caller owns commit and the untouched slots.
    let replay = try guest("results = []; round = 0; finished = false; add(); add()", fuel: 512, state: """
        @State private var nextID = 0
        @State private var finished = false
        @State private var best = 0
        private func add() {
            results.append(Entry(id: nextID, points: round))
            nextID += 1
            round += 1
        }
        """)
    var nextID = 32
    var round = 17
    var results = (0..<32).map { (id: $0, points: $0) }
    func add() {
        results.append((id: nextID, points: round))
        nextID += 1
        round += 1
    }
    var frames: [[Int]] = []
    for _ in 0..<32 {
        results = []
        round = 0
        add()
        add()
        frames.append([round, results.count, nextID, 0, 99] + results.flatMap { [$0.id, $0.points] })
    }
    let checkReplay = """
        const assert = require("node:assert/strict");
        const bytes = require("fs").readFileSync(process.argv[1]);
        const g = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
        const page = Buffer.from(g.memory.buffer);
        for (const base of [8192,8448]) {
            [17,32,2147483646,1,99].forEach((v,i)=>page.writeUInt32LE(v,base+8*i));
        }
        for (const base of [9216,12800]) for (let i=0;i<32;i++) {
            page.writeUInt32LE(i,base+64*i);
            page.writeUInt32LE(i,base+64*i+8);
        }
        const before = Buffer.from(page);
        assert.throws(g.ftls_action3_0, WebAssembly.RuntimeError); // Second increment overflows.
        assert.ok(page.equals(before));
        for (const base of [8192,8448]) page.writeUInt32LE(32,base+16);
        for (const frame of JSON.parse(process.argv[2])) {
            const expected = Buffer.from(page);
            expected.fill(0,12800,14848);
            frame.slice(0,5).forEach((v,i)=>expected.writeUInt32LE(v,8448+8*i));
            frame.slice(5).forEach((v,i)=>expected.writeUInt32LE(v,12800+64*(i>>1)+8*(i&1)));
            assert.equal(g.ftls_action3_0(),15);
            assert.ok(page.equals(expected), "mismatched reset for nextID " + frame[2]);
            page.copy(page,8192,8448,8480);
            page.copy(page,9216,12800,14848);
        }
        """
    let reference = String(decoding: try JSONEncoder().encode(frames), as: UTF8.self)
    try run(["node", "-e", checkReplay, replay, reference])

    // An insertion and a row scan both use the action's scratch locals.
    // The candidate must include both changes, or neither on a late trap.
    let combined = try guest("selected.insert(4); round += 1; results.append(Entry(id: round, points: round))",
                             fuel: 512, state: "@State private var selected: Set<Int> = []")
    let checkInsertion = """
        const assert = require("node:assert/strict");
        const bytes = require("fs").readFileSync(process.argv[1]);
        const g = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
        const page = Buffer.from(g.memory.buffer);
        const initial = Buffer.from(page);
        for (const [old, wanted, id] of [[[2,6],[2,4,6],9], [[2,6],[2,4,6],7], [[2,4,6],[2,4,6],7]]) {
            initial.copy(page);
            for (const start of [8192,8448]) {
                page.writeUInt32LE(8, start);
                page.writeUInt32LE(1, start + 8);
                page.writeUInt32LE(old.length, start + 16);
            }
            for (const start of [11520,15104]) old.forEach((key,i)=>page.writeUInt32LE(key,start+8*i));
            for (const start of [9216,12800]) page.writeUInt32LE(id,start);
            const expected = Buffer.from(page);
            if (id === 9) {
                assert.throws(g.ftls_action3_0, WebAssembly.RuntimeError);
            } else {
                assert.equal(g.ftls_action3_0(),7);
                expected.writeUInt32LE(9,8448);
                expected.writeUInt32LE(2,8456);
                expected.writeUInt32LE(wanted.length,8464);
                wanted.forEach((key,i)=>expected.writeUInt32LE(key,15104+8*i));
                expected.writeUInt32LE(9,12864);
                expected.writeUInt32LE(9,12872);
            }
            assert.ok(page.equals(expected), "row and set updates must commit together");
        }
        """
    try run(["node", "-e", checkInsertion, combined])
    let script = """
        const assert = require("node:assert/strict");
        function load(index, round, ids) {
            const bytes = require("fs").readFileSync(process.argv[index]);
            const g = new WebAssembly.Instance(new WebAssembly.Module(bytes)).exports;
            const page = Buffer.from(g.memory.buffer);
            for (const start of [8192,8448]) {
                page.writeUInt32LE(round, start);
                page.writeUInt32LE(ids.length, start + 8);
            }
            for (const start of [9216,12800]) ids.forEach((id,i)=>page.writeUInt32LE(id,start+64*i));
            return {page, act:g.ftls_action3_0, cell:p=>page.readBigUInt64LE(p)};
        }
        function refuse({page,act}) {
            const before = Buffer.from(page);
            assert.throws(act, WebAssembly.RuntimeError);
            assert.ok(page.equals(before), "rejected action changed memory");
        }
        refuse(load(1, 8, [7]));
        refuse(load(2, 2147483647, [7]));
        const reset = load(2, 8, [7]);
        assert.equal(reset.act(),3);
        assert.equal(reset.cell(8192),8n);
        assert.equal(reset.cell(9216),7n);
        assert.equal(reset.cell(8448),9n);
        assert.equal(reset.cell(8456),0n);
        assert.equal(reset.cell(12800),0n);
        refuse(load(3, 8, [7])); // The scalar update runs out of fuel after the edit.
        refuse(load(4, 2147483647, [7]));
        refuse(load(4, 7, [7]));
        refuse(load(5, 1, [7]));
        const appended = load(4, 8, [7]);
        assert.equal(appended.act(),3);
        assert.equal(appended.cell(8448),9n);
        assert.equal(appended.cell(8456),2n);
        assert.equal(appended.cell(12800),7n);
        assert.equal(appended.cell(12864),8n);
        const changed = load(5, 0, [7]);
        assert.equal(changed.act(),2);
        assert.equal(changed.cell(12800),9n);
        assert.equal(changed.cell(12808),2n);
        refuse(load(6, 8, [])); // Scalar computed, no fuel for the append.
        refuse(load(7, 8, [9])); // Its new ID already exists.
        const forwarded = load(7, 8, [8]);
        assert.equal(forwarded.act(),3);
        assert.equal(forwarded.cell(8448),9n);
        assert.equal(forwarded.cell(12864),9n);
        assert.equal(forwarded.cell(12872),9n);
        refuse(load(8, 8, [])); // Second increment runs out of fuel.
        refuse(load(9, 2147483646, [])); // Second increment overflows.
        const advanced = load(9, 8, []);
        assert.equal(advanced.act(),3);
        assert.equal(advanced.cell(8192),8n);
        assert.equal(advanced.cell(8448),10n);
        assert.equal(advanced.cell(12800),9n);
        assert.equal(advanced.cell(12808),9n);
        refuse(load(10, 0, [])); // The second append exhausts fuel.
        refuse(load(11, 0, [1])); // Only the second key collides.
        refuse(load(11, 0, Array.from({length:31}, (_,i)=>i+2)));
        const grown = load(11, 0, [4]);
        assert.equal(grown.act(),3);
        assert.equal(grown.cell(8456),3n);
        assert.equal(grown.cell(12800),4n);
        assert.equal(grown.cell(12864),0n);
        assert.equal(grown.cell(12928),1n);
        const cleared = load(12, 8, [0,1,2]);
        assert.equal(cleared.act(),3);
        assert.equal(cleared.cell(8192),8n);
        assert.equal(cleared.cell(8448),1n);
        assert.equal(cleared.cell(8456),2n);
        assert.equal(cleared.cell(12800),0n);
        assert.equal(cleared.cell(12864),1n);
        assert.equal(cleared.cell(12928),0n);
        """
    let reset = "results = []; round += 1"
    var guests = try [guest(reset, fuel: 2), guest(reset, fuel: 512)]
    let append = "results.append(Entry(id: round, points: 1)); round += 1"
    guests += try [guest(append, fuel: 4), guest(append, fuel: 512),
                   guest("results[round] = Entry(id: 9, points: 2)", fuel: 512)]
    let forwarded = "round += 1; results.append(Entry(id: round, points: round))"
    guests += try [guest(forwarded, fuel: 2), guest(forwarded, fuel: 512)]
    let twice = forwarded + "; round += 1"
    guests += try [guest(twice, fuel: 3), guest(twice, fuel: 512)]
    let grow = append + "; results.append(Entry(id: round, points: 2))"
    guests += try [guest(grow, fuel: 4), guest(grow, fuel: 512),
                   guest("results = []; round = 0; " + grow, fuel: 512)]
    try run(["node", "-e", script] + guests)
    print("Snapshot action state and trap checks passed")
}
