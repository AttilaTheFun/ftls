const {chromium} = require("playwright-core");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");

function checkCompilerMemory() {
    // Inspect the actual linked reactor. Section 5 must declare one wasm32
    // memory with an explicit maximum of 2,048 64 KiB pages.
    const bytes = fs.readFileSync("ftls.wasm");
    assert(WebAssembly.validate(bytes));
    let offset = 8;
    function unsigned() {
        let n = 0;
        for (let shift = 0; shift < 35; shift += 7) {
            const byte = bytes.readUInt8(offset++);
            n += (byte & 127) * 2 ** shift;
            if (!(byte & 128)) return n;
        }
        throw Error("invalid section length");
    }
    while (offset < bytes.length) {
        const section = bytes.readUInt8(offset++);
        const size = unsigned();
        if (section === 5) {
            assert.equal(unsigned(), 1);
            assert.equal(unsigned(), 1);
            assert(unsigned() <= 2048);
            assert.equal(unsigned(), 2048);
            return;
        }
        offset += size;
    }
    throw Error("compiler memory missing");
}

async function check() {
    checkCompilerMemory();
    const server = http.createServer((req, res) => {
        const types = {"/compiler.js":"text/javascript", "/live-view.js":"text/javascript", "/worker.js":"text/javascript", "/ftls.wasm":"application/wasm"};
        if (req.url === "/") {
            res.setHeader("Content-Type", "text/html");
            return res.end("<!doctype html><title>FTLS worker test</title>");
        }
        if (!Object.hasOwn(types, req.url)) {
            res.writeHead(404);
            return res.end();
        }
        res.setHeader("Content-Type", types[req.url]);
        res.end(fs.readFileSync("." + req.url));
    });
    const browser = await chromium.launch({executablePath: process.env.CHROMIUM});
    try {
        await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
        const page = await browser.newPage();
        page.on("console", msg => console.log(msg.text()));
        await page.goto("http://127.0.0.1:" + server.address().port);
        const source = fs.readFileSync("Radius.swift", "utf8");
        const results = await Promise.race([page.evaluate(async source => {
            const {FTLSCompiler} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            const contract = {entry: {name:"radiusV1", parameters:Array(4).fill("Float"), result:"Float"}, fuel:4096};
            try {
                const [plain, bad] = await Promise.all([
                    compiler.compile("func square(_ x: Int32) -> Int32 { x * x }"),
                    compiler.compile(source, {fuel: -1}),
                ]);
                const {instance} = await WebAssembly.instantiate(plain.wasm);
                if (instance.exports.square(9) !== 81 || !bad.diagnostic) throw Error("request routing failed");
                const miss = await compiler.compile("func check() -> Int32 { let K: Int32 = 2; return \u212a }");
                if (!miss.diagnostic?.includes("U+212A") || !miss.diagnostic.includes("Use NFC 'K'"))
                    throw Error("identifier spelling was lost in the Worker");
                const fixed = await compiler.compile("func check() -> Int32 { let K: Int32 = 2; return K }");
                if ((await WebAssembly.instantiate(fixed.wasm)).instance.exports.check() !== 2)
                    throw Error("corrected identifier did not recover");
                const casts = ["func wrap(_ x: Float, _ p: Float) -> Float { Float(Int32(x / p)) }"];
                for (const type of ["Float", "Double"]) {
                    for (const dest of ["Int32", "UInt32", "Int64", "UInt64"]) {
                        casts.push("func as" + type + dest + "(_ x: " + type + ") -> " + dest + " { " + dest + "(x) }");
                    }
                }
                const conversions = await compiler.compile(casts.join("\n"), {fuel:1, fuelPerCall:true});
                if (conversions.diagnostic) throw Error(conversions.diagnostic);
                const numbers = (await WebAssembly.instantiate(conversions.wasm)).instance.exports;
                if (numbers.wrap(-13, 6) !== -2) throw Error("wrong rounding");
                for (const type of ["Float", "Double"]) {
                    for (const dest of ["Int32", "UInt32", "Int64", "UInt64"]) {
                        const convert = numbers["as" + type + dest];
                        const signed = dest.startsWith("Int"), wide = dest.endsWith("64");
                        const bound = 2 ** ((wide ? 64 : 32) - (signed ? 1 : 0));
                        for (const bad of [NaN, Infinity, -Infinity, bound, signed ? -2 * bound : -1])
                            traps(() => convert(bad));
                        if (Number(convert(-0.75)) !== 0 || Number(convert(12.9)) !== 12 ||
                            (signed && Number(convert(-bound)) !== -bound))
                            throw Error("bad conversion " + type + dest);
                    }
                }
                const frame = {
                    entry: {name:"step", parameters:["Int32"], result:"Int32"},
                    fuel: 3, fuelPerCall: true,
                };
                const kernel = [
                    "func add(_ x: Int32) -> Int32 { x + 1 }",
                    "func step(_ n: Int32) -> Int32 {",
                    "    if n > 0 { return step(n - 1) }",
                    "    return add(n)",
                    "}",
                ].join("\n");
                const reusable = await compiler.compile(kernel, frame);
                if (reusable.diagnostic) throw Error(reusable.diagnostic);
                const mod = await WebAssembly.compile(reusable.wasm);
                if (WebAssembly.Module.imports(mod).length || WebAssembly.Module.exports(mod).length !== 2)
                    throw Error("unexpected frame ABI");
                const {step} = new WebAssembly.Instance(mod).exports;
                for (let i = 0; i < 1024; ++i) if (step(1) !== 1) throw Error("frame refill");
                function traps(run) {
                    try { run(); } catch (error) { if (error instanceof WebAssembly.RuntimeError) return; throw error; }
                    throw Error("expected fuel exhaustion");
                }
                traps(() => step(2)); // two recursive calls and add require four units
                if (step(-3) !== -2) throw Error("recovery after trap");
                const pair = await compiler.compile([
                    "struct Pair { var a: Float; var b: Float }",
                    "func move(_ p: Pair) -> Pair { Pair(a: p.b, b: p.a) }",
                    "func spin(_ n: Int32) -> Int32 {",
                    "    var i: Int32 = 0",
                    "    while i < n { i += 1 }",
                    "    return i",
                    "}",
                ].join("\n"), {fuelPerCall:true, fuel:3});
                if (pair.diagnostic) throw Error(pair.diagnostic);
                const {move, spin} = (await WebAssembly.instantiate(pair.wasm)).instance.exports;
                traps(() => spin(2));
                if (spin(1) !== 1 || move(1, 2).join() !== "2,1" || move(3, 4).join() !== "4,3")
                    throw Error("loop and multi-value refill");
                const untyped = await compiler.compile(kernel, {fuelPerCall:true, fuel:1});
                const functions = (await WebAssembly.instantiate(untyped.wasm)).instance.exports;
                traps(() => functions.step(0));
                if (functions.add(1) !== 2 || functions.add(3) !== 4) throw Error("multiple exports");
                const empty = await compiler.compile(kernel, {...frame, fuel:0});
                const noFuel = (await WebAssembly.instantiate(empty.wasm)).instance.exports.step;
                traps(() => noFuel(0));
                const originalMode = await compiler.compile(kernel, {...frame, fuelPerCall:false});
                const once = (await WebAssembly.instantiate(originalMode.wasm)).instance.exports.step;
                if (once(1) !== 1) throw Error("cumulative fuel");
                traps(() => once(0));
                for (const options of [{fuelPerCall:true, liveView:true}, {...frame, floatBatch:true}, {...frame, fuelPerCall:1}]) {
                    if (!(await compiler.compile(kernel, options)).diagnostic) throw Error("invalid invocation contract");
                }
                let active, original;
                const edits = [
                    source,
                    source.replace("bulge * 4", "bulge * 8"),
                    source.replace("bulge * 4", "missing * 4"),
                    source.replace("_ t: Float", "_ t: Double"),
                    source.replace("    base +", "    var i: Int32 = 0\n    while i < 5000 { i += 1 }\n    return base +"),
                    source.replace("bulge * 4", "bulge * 2"),
                ];
                const outputs = [];
                for (const edit of edits) {
                    const result = await compiler.compile(edit, contract);
                    let diagnostic = result.diagnostic;
                    if (result.wasm) {
                        const candidate = await WebAssembly.compile(result.wasm);
                        const {exports} = await WebAssembly.instantiate(candidate);
                        try {
                            // Validate a complete profile before publishing the replacement.
                            for (let i = 0; i <= 512; ++i) {
                                const radius = exports.radiusV1(i / 512, 2, 1, 1);
                                if (!(radius > 0 && radius <= 32)) throw Error("bad radius");
                            }
                            active = candidate;
                            original ??= Array.from(result.wasm);
                        } catch (error) {
                            if (!(error instanceof WebAssembly.RuntimeError)) throw error;
                            diagnostic = "Wasm trap";
                        }
                    }
                    if (!active) throw Error(diagnostic || "no live module");
                    const {exports} = await WebAssembly.instantiate(active);
                    outputs.push([exports.radiusV1(0.5, 2, 1, 1), diagnostic || ""]);
                }
                return {outputs, original};
            } finally { compiler.close(); }
        }, source), new Promise((_, reject) => {
            setTimeout(() => reject(Error("worker timeout")), 30000).unref();
        })]);
        const {outputs, original} = results;
        assert.deepEqual(outputs.map(row => row[0]), [2.5, 3.5, 3.5, 3.5, 3.5, 2]);
        assert.match(outputs[2][1], /error:.*missing/);
        assert.match(outputs[3][1], /expected nonthrowing Wasm entry 'radiusV1/);
        assert.equal(outputs[4][1], "Wasm trap");
        const bits = await page.evaluate(require("./verify-radius.cjs"), original);
        const stock = require("node:child_process").execFileSync("./reference", {encoding: "utf8"});
        assert.equal(bits.join("\n") + "\n", stock);
        const bulk = await page.evaluate(async source => {
            const {FTLSCompiler, compileFloatBatch} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            function mustFail(action, type) {
                try { action(); } catch (error) { if (error instanceof type) return; throw error; }
                throw Error("Expected rejection");
            }
            try {
                const rows = new Float32Array(513 * 4);
                for (let i = 0; i <= 512; ++i) rows.set([i / 512, 1.25, 0.625, 0.375], i * 4);
                const options = {name:"radiusV1", arity:4, fuel:1028};
                const active = await compileFloatBatch(compiler, source, options);
                if (WebAssembly.Module.imports(active.module).length) throw Error("unexpected batch import");
                const {ftls_io1, ftls_map1} = new WebAssembly.Instance(active.module).exports;
                if (ftls_io1.buffer.byteLength !== 131072 || ftls_map1(0) !== 0) throw Error("batch memory");
                mustFail(() => ftls_io1.grow(1), RangeError);
                mustFail(() => ftls_map1(-1), WebAssembly.RuntimeError);
                mustFail(() => ftls_map1(active.capacity + 1), WebAssembly.RuntimeError);
                mustFail(() => active.evaluate(rows.subarray(1)), RangeError);
                mustFail(() => active.evaluate(new Float32Array(4 * (active.capacity + 1))), RangeError);

                const first = active.evaluate(rows);
                const starved = await compileFloatBatch(compiler, source, {...options, fuel:1027});
                mustFail(() => starved.evaluate(rows), WebAssembly.RuntimeError);
                let diagnostic;
                try { await compileFloatBatch(compiler, source, {...options, arity:3}); }
                catch (error) { diagnostic = error.message; }
                if (!diagnostic?.includes("radiusV1")) throw Error("missing batch diagnostic");
                const repeated = active.evaluate(rows);
                if (!repeated.every((v, i) => v === first[i])) throw Error("changed active result");
                const edited = await compileFloatBatch(compiler, source.replace("bulge * 4", "bulge * 8"), options);
                if (edited.evaluate(rows)[256] === first[256]) throw Error("stale batch");
                const single = await compileFloatBatch(compiler,
                    "func twice(_ x: Float) -> Float { x + x }\nfunc apply(_ x: Float) -> Float { twice(x) }",
                    {name:"apply", arity:1});
                const full = new Float32Array(single.capacity).fill(3);
                full[full.length - 1] = 5;
                const result = single.evaluate(full);
                if (result.length !== 16384 || result[0] !== 6 || result.at(-1) !== 10)
                    throw Error("wrong batch capacity or call target");
                return Array.from(new Uint32Array(first.buffer));
            } finally { compiler.close(); }
        }, source);
        assert.deepEqual(bulk, bits);
        console.log("One Float batch matched 513 Swift results. Capacity, fuel, edits and recovery passed.");
        const chain = await page.evaluate(async ([source, dynamic, choice]) => {
            const {FTLSCompiler, compileModifiers, prepareModifiers} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            const amount = {label:"amount", type:"Float", hasDefault:true};
            const schema = {
                version:1, module:"ShakerScene", receiver:"Node", entry:"finish",
                methods:[
                    ...["oak", "steel"].map(name => ({module:"ShakerScene", name})),
                    ...["varnished", "scratched", "dusty", "dirty", "rusty", "wet"].map(name =>
                        ({module:"ShakerScene", name, parameters:[amount]})),
                    {module:"Physics", name:"physical", parameters:[
                        {label:"mass", type:"Float"},
                        {label:"bounce", type:"Float", hasDefault:true},
                        {label:"friction", type:"Float", hasDefault:true},
                    ]},
                    {module:"Destruction", name:"destructible", parameters:[
                        {label:"energy", type:"Float", hasDefault:true},
                        {label:"pieces", type:"Int", hasDefault:true},
                    ]},
                ],
            };
            try {
                const pending = compileModifiers(compiler, source, schema);
                schema.methods[1].name = "changed";
                const first = await pending;
                schema.methods[1].name = "steel";
                const {instance} = await WebAssembly.instantiate(first.wasm);
                const {ftls_apply1, ftls_ops1} = instance.exports;
                if (ftls_apply1() !== 0x100000005n) throw Error("wrong interface version or count");
                let trapped = false;
                try { ftls_apply1(); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
                if (!trapped) throw Error("expected exhausted modifier guest");
                let rejected = 0;
                for (const edit of [source.replace("import Physics", ""),
                                    source.replace("pieces: 7", "pieces: 1.5"),
                                    source.replace("mass: 0.65", "mass: unknown")]) {
                    try { await compileModifiers(compiler, edit, schema); }
                    catch (e) { if (!e.message.includes("error:")) throw e; ++rejected; }
                }
                const edit = source.replace("steel().dirty().wet()", "oak().varnished().scratched().dusty()")
                    .replace("mass: 0.65", "mass: 100, friction: 1.5").replace("energy: 0.8, pieces: 7", "pieces: 9");
                const next = await compileModifiers(compiler, edit, schema);
                const fresh = await compileModifiers(compiler, source, schema);
                if (!first.wasm.every((b, i) => b === fresh.wasm[i]) || first.wasm.length !== fresh.wasm.length)
                    throw Error("recovery changed the module");
                const inspector = {...schema, version:2, floatInputs:["weight", "weathering"]};
                const program = await prepareModifiers(compiler, dynamic, inspector);
                const a = {weight:1, weathering:0.25};
                const b = {weight:1.75, weathering:0.7};
                const snapshots = [program.evaluate(a).operations, program.evaluate(b).operations];
                for (const invalid of [{weight:1}, {...a, weight:1e50}, {...a, weight:NaN}, {...a, weathering:"1"}]) {
                    try { program.evaluate(invalid); throw Error("accepted invalid input"); }
                    catch (error) { if (!error.message.includes("finite Float")) throw error; }
                }
                const bad = await prepareModifiers(compiler, dynamic.replace("weight * 0.65", "weight / 0"), inspector);
                try { bad.evaluate(a); throw Error("accepted infinity"); }
                catch (error) { if (!error.message.includes("Nonfinite")) throw error; }
                snapshots.push(program.evaluate(a).operations);
                const select = {...inspector, entry:"weathered"};
                const chosen = await prepareModifiers(compiler, choice, select, {fuel:3});
                const edits = [a, b, {...b, weathering:0.5}, {...b, weight:1}, a];
                const choices = edits.map(input => chosen.evaluate(input).operations);
                // Reuse the same guest to exercise both ranges and the fuel limit.
                const raw = (await WebAssembly.instantiate(chosen.wasm)).instance.exports;
                const captures = [];
                const headers = [b, a, b].map(x => {
                    const header = raw.ftls_apply2(x.weight, x.weathering);
                    const length = Number(header & 0xffffffffn) * 32;
                    captures.push({header:String(header), bytes:Array.from(new Uint8Array(raw.ftls_ops1.buffer, 0, length))});
                    return header;
                });
                if (headers[0] !== 0x200000003n || headers[1] !== 0x200000002n || headers[2] !== headers[0])
                    throw Error("incorrect table selection");
                trapped = false;
                try { raw.ftls_apply2(1, 1); } catch (error) { trapped = error instanceof WebAssembly.RuntimeError; }
                if (!trapped) throw Error("expected exhausted choice guest");
                const empty = await prepareModifiers(compiler, choice.replace("node.oak().physical(mass: weight)", "node"), select);
                if (empty.evaluate(a).operations.length !== 0) throw Error("unexpected operation on passthrough");
                const withBody = body => choice.slice(0, choice.indexOf("{") + 1) + body + "}";
                const full = withBody("let a = node" + ".wet()".repeat(24) +
                    "; let b: Node = a" + ".wet()".repeat(24) +
                    "; return weight > 1 ? b" + ".wet()".repeat(16) + " : b");
                const fused = await prepareModifiers(compiler, full, select);
                if (fused.evaluate(b).operations.length !== 64 || fused.evaluate(a).operations.length !== 48)
                    throw Error("incorrect fused modifier count");
                const invalidArm = await prepareModifiers(compiler,
                    choice.replace("weight * 0.65", "weight / 0"), select);
                invalidArm.evaluate(a);
                try { invalidArm.evaluate(b); throw Error("accepted infinity in selected branch"); }
                catch (error) { if (!error.message.includes("Nonfinite")) throw error; }
                return [rejected, first.operations, next.operations, ftls_ops1.buffer.byteLength, snapshots, choices, captures, Array.from(new Uint8Array(chosen.wasm))];
            } finally { compiler.close(); }
        }, ["Finish.swift", "FinishInputs.swift", "FinishChoice.swift"].map(file => fs.readFileSync(file, "utf8")));
        assert.equal(chain[0], 3);
        assert.deepEqual(chain[1].map(op => [op.name, op.arguments]), [
            ["steel", {}], ["dirty", {}], ["wet", {}], ["physical", {mass:Math.fround(0.65)}],
            ["destructible", {energy:Math.fround(0.8), pieces:7}],
        ]);
        assert.deepEqual(chain[2].map(op => [op.name, op.arguments]), [
            ["oak", {}], ["varnished", {}], ["scratched", {}], ["dusty", {}],
            ["physical", {mass:100, friction:1.5}], ["destructible", {pieces:9}],
        ]);
        assert.equal(chain[3], 65536);
        fs.writeFileSync("operations.json", JSON.stringify(chain[1]));
        fs.writeFileSync("samples.json", JSON.stringify(chain[6]));
        fs.writeFileSync("choice.wasm", Buffer.from(chain[7]));
        const choices = chain[5];
        assert.deepEqual(choices.map(ops => ops.map(op => op.name)), [
            ["oak", "physical"], ["steel", "rusty", "physical"], ["steel", "rusty", "physical"],
            ["oak", "physical"], ["oak", "physical"]
        ]);
        assert.deepEqual(choices[0], choices[4]);
        fs.writeFileSync("choices.json", JSON.stringify(choices));
        const snapshots = chain[4];
        assert.deepEqual(snapshots[0], snapshots[2]);
        assert.equal(snapshots[1][2].arguments.mass, Math.fround(1.75 * Math.fround(0.65)));
        assert.equal(snapshots[1][1].arguments.amount, Math.fround(0.7));
        fs.writeFileSync("snapshots.json", JSON.stringify(snapshots));
        console.log("Ordered modifier chains, argument masks, edits and diagnostics passed.");
        const view = await page.evaluate(async () => {
            const {FTLSCompiler} = await import("/compiler.js");
            const {compileView} = await import("/live-view.js");
            const compiler = new FTLSCompiler();
            const source = String.raw`import SwiftUI
                @main
                struct TapApp: App {
                    var body: some Scene { WindowGroup { NavigationStack { Taps() } } }
                }
                struct Taps: View {
                    @State private var score = 2
                    var body: some View {
                        VStack(spacing: 16) {
                            Text("A long caption ✨").font(.title2)
                            Text("Score \(score)").foregroundColor(.secondary)
                            Button("Add") { score += 1 }.buttonStyle(.borderedProminent)
                            Button("Double") { score = score * 2 }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .navigationTitle("Tap")
                    }
                }`;
            try {
                const first = await compileView(compiler, source, {fuel:1});
                const edited = await compileView(compiler, source.replace("+= 1", "+= 3"));
                const changed = await compileView(compiler, source.replaceAll("score", "amount"));
                const commands = first.body();
                let trapped = false;
                try { first.action(0, 2147483647); }
                catch (error) { trapped = error instanceof WebAssembly.RuntimeError; }
                return {
                    text: commands.find(op => op.name === "text").text,
                    operations: commands.map(op => op.name),
                    same: first.identity === edited.identity, distinct: first.identity !== changed.identity,
                    trapped, score: edited.action(0, first.action(1, first.action(0, first.initial))),
                };
            } finally { compiler.close(); }
        });
        assert.deepEqual(view, {
            text: "A long caption ✨", same:true, distinct:true, trapped:true, score:9,
            operations: ["screen","stateInt","stack","text","font","beginKey","keyLiteral","keyInt",
                         "endKey","color","button","buttonStyle","button","end","inset",
                         "expandBoth","navigationTitle"],
        });
        console.log("Live screen, UTF-8, checked actions and state identity passed.");
        // Independent host for this fixture only. Shaker validates module
        // sections and the entire operation grammar before publication.
        const shared = await page.evaluate(async () => {
            const {FTLSCompiler} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            function check(ok) { if (!ok) throw Error("unexpected shared view"); }
            async function prepare(source, previous) {
                const {wasm, diagnostic} = await compiler.compile(source, {sharedView:true, fuel:1});
                if (diagnostic) throw Error(diagnostic);
                const module = await WebAssembly.compile(wasm);
                check(WebAssembly.Module.imports(module).length === 0);
                const guest = new WebAssembly.Instance(module).exports;
                check(guest.memory.buffer.byteLength === 65536);
                let fixed = false;
                try { guest.memory.grow(1); } catch (e) { fixed = e instanceof RangeError; }
                check(fixed);
                const size = guest.ftls_plan2();
                check(size >= 6 && size <= 65536);
                const data = new DataView(guest.memory.buffer, 0, size);
                const decoder = new TextDecoder("utf-8", {fatal:true, ignoreBOM:true});
                const count = data.getUint16(4, true);
                check(data.getUint32(0) === 0x46545632 && count <= 1024);
                const arities = [1,1,1,4,0,1,0,0,1,0,1,1,2,1,0,0,0];
                let offset = 6, name;
                const states = [], actions = [], operations = [];
                for (let i = 0; i < count; i++) {
                    const op = data.getUint8(offset), n = data.getUint8(offset+1);
                    const length = data.getUint16(offset+2, true);
                    offset += 4;
                    check(n === arities[op] && offset + n*8 + length <= size);
                    const args = Array.from({length:n}, (_, j) => op === 3 && j === 3
                        ? data.getFloat64(offset+8*j, true) : Number(data.getBigUint64(offset+8*j, true)));
                    offset += n*8;
                    const text = decoder.decode(new Uint8Array(data.buffer, offset, length));
                    offset += length;
                    operations.push(op);
                    if (op === 0) {
                        check(i === 0 && length > 0 && length <= 128);
                        name = text;
                    } else if (op === 1 || op === 2) {
                        check(name && i === states.length+1 && states.length < 32 && length > 0 && length <= 128);
                        check(!states.some(s => s.name === text) && args[0] <= (op === 1 ? 2147483647 : 1));
                        const old = previous?.name === name && previous.states.find(s => s.name === text);
                        if (old && old.type !== op) throw Error("slot type changed");
                        states.push({name:text, type:op, value:old ? old.value : args[0]});
                    } else if (op === 8) {
                        check(states[args[0]]?.name === "score" && states[args[0]].type === 1);
                    } else if (op === 12) {
                        check(args[0] === actions.length && args[0] < 64 && states[args[1]]);
                        actions.push(args[1]);
                    } else if (op === 3) check(args[3] === 16);
                    else if (op === 5) check(text === "Ready ✨");
                }
                check(offset === size && Object.keys(guest).length === 2 + actions.length);
                check(operations.join() === "0,1,2,3,5,6,8,9,12,12,4" ||
                      operations.join() === "0,2,1,3,5,6,8,9,12,12,4");
                return {name, states, tap(index) {
                    const state = states[actions[index]];
                    const value = guest["ftls_action2_" + index](state.value);
                    check(state.type === 1 || value === 0 || value === 1);
                    state.value = value;
                    return value;
                }};
            }
            const source = String.raw`import SwiftUI
                struct Counter: View {
                    @State private var score = 0
                    @State private var ready = false
                    var body: some View {
                        VStack(spacing: 16) {
                            Text("Ready ✨")
                            Text("\(score)")
                            Button("Add") { score += 1 }
                            Button("Change") { ready = !ready }
                        }
                    }
                }`;
            try {
                const first = await prepare(source);
                check(first.tap(0) === 1 && first.tap(1) === 1);
                const edit = source.replace("ready = false", "score = 99")
                    .replace("score = 0", "ready = false")
                    .replace("+= 1", "+= 4");
                const next = await prepare(edit, first);
                check(next.tap(0) === 5 && next.tap(1) === 0);
                let rejected = false;
                try { await prepare(edit.replace("ready = false","ready = 0").replace("= !ready", "+= 1"), next); }
                catch (e) { rejected = e.message === "slot type changed"; }
                check(rejected);
                for (const options of [{}, {liveView:true}, {floatBatch:true}, {modifiers:[]}, {fuelPerCall:true}]) {
                    const {diagnostic} = await compiler.compile(!Object.keys(options).length
                        ? edit + "}" : edit, {sharedView:true, ...options});
                    check(diagnostic);
                }
                check(next.tap(0) === 9 && first.tap(0) === 2 && first.states[1].value === 1);
                const reset = await prepare(edit.replace("Counter:", "Other:"), next);
                check(reset.tap(0) === 103);
                const rename = await prepare(edit.replaceAll("ready","flag"), first);
                check(rename.tap(1) === 1);
                return next.states;
            } finally { compiler.close(); }
        });
        await page.evaluate(async () => {
            const {FTLSCompiler} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            const modules = ["CoreGraphics","Foundation","FoundationEssentials","FoundationNetworking",
                "FoundationInternationalization","IsomerFoundationInternationalization",
                "WASILibc","IsomerDispatchTime","Observation"];
            const active = modules.map(name => "canImport("+name+")").concat("!canImport(MapKit)", "!canImport(UIKit)");
            const screen = [
                "#if " + active.join(" && "), "import SwiftUI", "import Foundation",
                "struct Board: View {",
                "    @State private var drag: CoreGraphics.CGSize = .zero",
                "    private let inset: CoreGraphics.CGFloat = 6.125",
                '    var body: some View { Text("Tile").offset(x: drag.width, y: inset) }',
                "}", "#else", "import WrongSDK", "#endif"
            ].join("\n");
            const compile = (source, name = "BoardApp") => compiler.compilePackage({
                version:1, identity:"geometry", package:"Panel", product:"Panel", entry:name,
                modules:[{id:"scene",moduleName:name,kind:"executable",dependencies:[],sources:[
                    {path:"Sources/Entry.swift",source:"import SwiftUI\n@main struct Entry: App { var body: some Scene { WindowGroup { Board() } } }"},
                    {path:"Sources/Panel.swift",source}
                ]}]
            });
            try {
                for (const name of modules) {
                    const result = await compile(screen, name);
                    if (result.wasm || !result.diagnostic?.includes("FTLS reserves '" + name + "'")) {
                        throw Error(result.diagnostic || "accepted SDK module " + name);
                    }
                }
                for (const owner of ["Foundation", "CoreGraphics"]) {
                    const {wasm, diagnostic} = await compile(screen.replace("import Foundation", "import " + owner));
                    if (!wasm) throw Error(diagnostic);
                    const guest = new WebAssembly.Instance(new WebAssembly.Module(wasm)).exports;
                    const bytes = new DataView(guest.memory.buffer);
                    bytes.setFloat64(8192, -12.75, true);
                    bytes.setFloat64(8448, -12.75, true);
                    const tail = 16384 + guest.ftls_plan3() - 28;
                    if (bytes.getUint8(tail) !== 38 || bytes.getUint8(tail+1) !== 2 ||
                        bytes.getBigUint64(tail+12,true) !== 13846739266815655936n ||
                        bytes.getBigUint64(tail+20,true) !== 4618582155356798976n) throw Error("wrong geometry");
                    const bad = await compile(screen.replace("6.125", "URLSession.shared"));
                    if (bad.wasm || !bad.diagnostic?.includes("Panel.swift:6:") ||
                        !bad.diagnostic.includes("URLSession")) throw Error("wrong missing API diagnostic");
                }
            } finally { compiler.close(); }
        });
        const project = {
            version: 1, identity: "rules-demo", package: "Scoreboard", product: "Points", entry: "ScoreApp",
            modules: [
                {id:"logic", moduleName:"Rules", kind:"library", dependencies:[], sources:[
                    {path:"Sources/Rules/Score.swift",source:"public func score(_ x: Int) -> Int { x + 1 }"},
                ]},
                {id:"application", moduleName:"ScoreApp", kind:"executable", dependencies:["logic"], sources:[
                    {path:"Sources/ScoreApp/Entry.swift", source:`import SwiftUI
@main struct Entry: App { var body: some Scene { WindowGroup { Scoreboard() } } }`},
                    {path:"Sources/ScoreApp/Scoreboard.swift",source:String.raw`import SwiftUI
import Rules
struct Scoreboard: View {
    @State private var points = 0
    var body: some View {
        VStack {
            Text("Points \(points)")
            Button("Score") { points = score(points) }
        }
    }
}`},
                ]},
            ],
        };
        await page.evaluate(async graph => {
            const {FTLSCompiler} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            function check(ok) { if (!ok) throw Error("invalid package result"); }
            async function guest() {
                const {wasm, diagnostic} = await compiler.compilePackage(graph);
                if (diagnostic) throw Error(diagnostic);
                const mod = await WebAssembly.compile(wasm);
                check(!WebAssembly.Module.imports(mod).length);
                const g = new WebAssembly.Instance(mod).exports;
                const data = new DataView(g.memory.buffer);
                function read() { return data.getBigInt64(8192, true); }
                function show(n) {
                    data.setBigInt64(8192, BigInt(n), true);
                    check(g.ftls_plan3() > 16 && read() === BigInt(n));
                }
                function tap(n) {
                    check(g.ftls_action3_0() === 1 && data.getBigInt64(8448,true) === BigInt(n));
                    show(n);
                }
                return {show, tap, read};
            }
            try {
                const original = await guest();
                original.show(0); original.tap(1); original.tap(2);
                const rule = graph.modules[0].sources[0];
                const source = rule.source;
                rule.source = source.replace("+ 1", "+ 3");
                const changed = await guest();
                changed.show(original.read()); changed.tap(5);
                rule.source += " }";
                const failed = await compiler.compilePackage(graph);
                check(!failed.wasm && failed.diagnostic.includes(rule.path));
                changed.tap(8);
                rule.source = source.replace("+ 1", "+ 3");
                const fresh = await guest();
                fresh.show(0); fresh.tap(3);
                const inferred = structuredClone(graph);
                const file = inferred.modules[0].sources[0];
                file.source = "public func score(_ x: Int) -> Int { let step = 3; return x + step }";
                const strict = await compiler.compilePackage(inferred);
                check(!strict.wasm && strict.diagnostic.includes(file.path));
                const fast = await compiler.compilePackage(inferred, {typeChecking:"fast",fuel:2048});
                if (fast.diagnostic) throw Error(fast.diagnostic);
                const gFast = (await WebAssembly.instantiate(fast.wasm)).instance.exports;
                check(gFast.ftls_action3_0() === 1 && new DataView(gFast.memory.buffer).getBigInt64(8448,true) === 3n);
                const again = await compiler.compilePackage(inferred, {typeChecking:"explicit",fuel:2048});
                check(!again.wasm && again.diagnostic.includes(file.path));
                for (const options of [{fuel:-1},{fuel:null},{typeChecking:"unknown"},{defines:["FLAG"]},null])
                    check((await compiler.compilePackage(graph,options)).diagnostic);
                const empty = await compiler.compilePackage(graph, {fuel:0});
                const dry = (await WebAssembly.instantiate(empty.wasm)).instance.exports;
                let trapped = false;
                try { dry.ftls_action3_0(); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
                check(trapped);
                for (const edit of [
                    g => g.version++,
                    g => g.identity = "..",
                    g => g.modules[0].sources.push({...g.modules[0].sources[0],
                        path:"nested/" + g.modules[0].sources[0].path}),
                    g => g.modules[1].resources = ["board.png"],
                    g => g.modules[1].dependencies = ["missing"],
                    g => g.modules[1].sources[0].path = "../Entry.swift",
                    g => g.modules[1].moduleName = g.modules[0].moduleName,
                    g => g.modules[0].sources[0].source += "\0",
                    g => g.modules[0].sources[0].source = " ".repeat(262144),
                ]) {
                    const bad = structuredClone(graph);
                    edit(bad);
                    check((await compiler.compilePackage(bad)).diagnostic);
                }
                const recovered = await guest();
                recovered.show(changed.read()); recovered.tap(11);
                const wide = structuredClone(graph);
                for (let i = 0; i < 30; ++i) {
                    const name = "Aux" + i;
                    wide.modules.at(-1).dependencies.push(name);
                    wide.modules.splice(-1, 0, {id:name, moduleName:name, kind:"library", dependencies:[],
                        sources:[{path:"Sources/" + name + "/Value.swift",
                                  source:"public func value" + i + "(_ n: Int) -> Int { n }"}]});
                }
                const expanded = await compiler.compilePackage(wide);
                check(expanded.wasm && WebAssembly.validate(expanded.wasm));
                wide.modules.push(wide.modules[0]);
                check((await compiler.compilePackage(wide)).diagnostic);
                const single = structuredClone(graph);
                const target = single.modules[1];
                target.dependencies = [];
                target.sources = [{path:"Sources/ScoreApp/Main.swift", source:
                    'import SwiftUI\n@main struct Book: App { var body: some Scene { WindowGroup { Page() } } }\n' +
                    'struct Page: View { var body: some View { Text("Read me").padding() } }\n#Preview { Page() }'}];
                single.modules = [target];
                const readOnly = await compiler.compilePackage(single);
                if (readOnly.diagnostic) throw Error(readOnly.diagnostic);
                const g = new WebAssembly.Instance(await WebAssembly.compile(readOnly.wasm)).exports;
                check(Object.keys(g).length === 2 && g.ftls_plan3() > 16);
                check(new Uint8Array(g.memory.buffer)[8] === 0);
                target.sources[0].source += "\n#Preview { Page() }";
                check((await compiler.compilePackage(single)).diagnostic);
                const back = await guest();
                back.show(11); back.tap(14);
            } finally { compiler.close(); }
        }, project);
        console.log("Resolved Swift package, linked snapshot, rule edits and recovery passed.");
        await page.evaluate(async graph => {
            const {FTLSCompiler} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            function check(ok, why = "invalid selected product") { if (!ok) throw Error(why); }
            async function refuse(result) {
                const {diagnostic, wasm, selection} = await result;
                check(diagnostic && !wasm && !selection, "unsupported product accepted");
                return diagnostic;
            }
            async function describe(project) {
                const {selection, diagnostic} = await compiler.describeProduct(project);
                check(selection, diagnostic);
                return selection;
            }
            async function module(project, selection, files) {
                const {wasm, diagnostic} = await compiler.compileProduct(project, selection, files);
                check(wasm, diagnostic);
                const mod = await WebAssembly.compile(wasm);
                check(!WebAssembly.Module.imports(mod).length);
                return new WebAssembly.Instance(mod).exports;
            }
            const header = "// swift-tools-version: 6.2\nimport PackageDescription\n";
            const manifest = header + [
                'let package = Package(name: "Board", products: [',
                '   .executable(name: "Points", targets: ["ScoreApp"])',
                '], targets: [',
                '   .target(name: "Rules"),',
                '   .executableTarget(name: "ScoreApp", dependencies: ["Rules"]),',
                '   .testTarget(name: "Specs", dependencies: ["Rules"]),',
                '])',
            ].join("\n");
            const files = graph.modules.flatMap(m => m.sources);
            const paths = ["Tests/Specs/Test.swift", ...files.map(f => f.path)];
            const project = {version:1, identity:"local", product:"Points", output:"snapshot", manifest, paths};
            try {
                const pending = compiler.describeProduct(project);
                project.paths = [];
                const {selection, diagnostic} = await pending;
                check(selection, diagnostic);
                project.paths = paths;
                check(selection.identity === "local" && selection.product === "Points");
                check(selection.output === "snapshot" && selection.version === 1);
                check(selection.targets.map(t => t.name).join() === "Rules,ScoreApp");
                check(selection.targets[1].dependencies.join() === "Rules");
                check(selection.targets.flatMap(t => t.paths).join() === paths.slice(1).join());

                const rule = files[0], original = rule.source;
                function tap(guest, before, after) {
                    const memory = new DataView(guest.memory.buffer);
                    memory.setBigInt64(8192, before, true);
                    check(guest.ftls_plan3() > 16 && guest.ftls_action3_0() === 1);
                    check(memory.getBigInt64(8448, true) === after);
                }
                const first = await module(project, selection, files.slice().reverse());
                tap(first, 0n, 1n); tap(first, 1n, 2n);
                rule.source = original.replace("+ 1","+ 3");
                const next = await module(project, selection, files);
                tap(next, 2n, 5n);
                rule.source += " }";
                const issue = await refuse(compiler.compileProduct(project, selection, files));
                check(issue.includes(rule.path), issue);
                tap(next, 5n, 8n);
                rule.source = original;

                for (const change of [{identity:"other"}, {output:"library"}, {product:"Lost"}, {version:2}])
                    await refuse(compiler.compileProduct(project, {...selection,...change}, files));
                const moved = structuredClone(selection);
                moved.targets[1].paths.push(moved.targets[0].paths.pop());
                moved.targets[0].paths.push(moved.targets[1].paths.shift());
                await refuse(compiler.compileProduct(project, moved, files));
                for (const bad of [
                    files.slice(1), [...files, files[0]], [...files, {path:paths[0],source:""}],
                    [{...rule, source:"x".repeat(131073)}, ...files.slice(1)],
                    [{...rule, source:"\0"}, ...files.slice(1)], [{...rule, source:"\ud800"}, ...files.slice(1)],
                ]) await refuse(compiler.compileProduct(project, selection, bad));
                for (const options of [{typeChecking:"compatible"}, {fuel:-1}, {unknown:true}])
                    await refuse(compiler.compileProduct(project, selection, files, options));
                for (const change of [
                    {paths:paths.slice(1)}, {paths:[...paths, paths[1]]}, {paths:Array(65).fill(paths[0])},
                    {manifest:manifest.padEnd(65537)}, {manifest:"x".repeat(524289)}, {files},
                    {output:"archive"}, {identity:""}, {manifest:manifest + "\n#if os(macOS)\n#endif"},
                ]) await refuse(compiler.describeProduct({...project,...change}));
                const unsupported = manifest.replace("products:", "platforms: compute(), products:");
                const message = await refuse(compiler.describeProduct({...project, manifest:unsupported}));
                check(message.includes("Package.swift:3:") && message.includes("expected '['"), message);
                check((await refuse(compiler.describeProduct({...project, manifest:""}))).includes("Package.swift:1:1"));
                // Many declarations still yield a small, exact read grant.
                const names = Array.from({length:32}, (_,i) => "M"+i);
                const catalog = (products, targets) => header + 'let package = Package(name:"Shelf",products:[' +
                    products.map(n => '.library(name:"'+n+'",targets:["'+n+'"])').join(",") +
                    '],targets:[' + targets.map(n => '.target(name:"'+n+'")').join(",") + '])';
                const shelf = {...project, product:"M31", output:"library", manifest:catalog(names,names),
                    paths:names.map(n => "Sources/"+n+"/Value.swift")};
                const last = await describe(shelf);
                check(last.targets.length === 1 && last.targets[0].name === "M31");
                for (const [products, targets, reason] of [
                    [[...names,"Next"], names, "32 products"], [names, [...names,"Next"], "32 targets"]
                ]) {
                    const tooMany = {...shelf, manifest:catalog(products,targets)};
                    check((await refuse(compiler.describeProduct(tooMany))).includes(reason));
                }
                const end = await module(shelf,last,paths => {
                    check(paths.length === 1 && paths[0] === shelf.paths[31]);
                    return [{path:paths[0],source:"public func value() -> Int32 { 31 }"}];
                });
                check(end.value() === 31);
                // The 32-module product is withheld. The independent read
                // grant for its leaf still works, even after stale delivery.
                let chain = shelf.manifest;
                for (let i = 1; i < names.length; ++i) {
                    chain = chain.replace('.target(name:"'+names[i]+'")',
                        '.target(name:"'+names[i]+'", dependencies:["'+names[i-1]+'"])');
                }
                const large = {...shelf, manifest:chain};
                let reads = 0;
                const blocked = await refuse(compiler.compileProduct(large, last, () => { reads++; return []; }));
                check(!reads && blocked.includes("M31") && blocked.includes("more than 8 targets"), blocked);
                const small = {...large, product:"M0"};
                const leaf = await module(small, await describe(small), paths => {
                    ++reads;
                    check(paths.length === 1 && paths[0] === shelf.paths[0]);
                    return [{path:paths[0],source:"public func value() -> Int32 { 19 }"}];
                });
                check(reads === 1 && leaf.value() === 19);
                tap(await module(project, selection, files), 8n, 9n);
                const targets = "platforms: [.macOS(.v14), .iOS(.v17)], products:";
                const app = {...project, manifest:manifest.replace("products:", targets)};
                const chosen = await describe(app);
                check(!selection.platforms && chosen.platforms.length === 2);
                check(chosen.platforms[0].name === "macos" && chosen.platforms[0].version === "14.0");
                check(chosen.platforms[1].name === "ios" && chosen.platforms[1].version === "17.0");
                const changed = {...app, manifest:app.manifest.replace(".v17", ".v18")};
                for (const [description, stale] of [[app,selection],[project,chosen],[changed,chosen]]) {
                    const issue = await refuse(compiler.compileProduct(description, stale, files));
                    check(issue.includes("platform metadata changed"), issue);
                }
                const {wasm:plain} = await compiler.compileProduct(project, selection, files);
                const {wasm:minimum} = await compiler.compileProduct(app, chosen, files);
                check(plain.length === minimum.length && plain.every((value,i) => minimum[i] === value));

                const pair = {version:1,identity:"local",product:"Both",output:"library",
                    paths:["Sources/Rules/A.swift","Sources/More/B.swift"],
                    manifest:header+'let package = Package(name: "Board", products: ['+
                        '.library(name: "Both", targets: ["More","Rules"])], targets: ['+
                        '.target(name: "Rules"), .target(name: "More", dependencies: ["Rules"])])'};
                const selectedPair = await describe(pair);
                check(selectedPair.roots.join() === "More,Rules");
                check(selectedPair.targets.map(t => t.name).join() === "Rules,More");
                const pairFiles = [
                    {path:pair.paths[0],source:"public func bump(_ n: Int32) -> Int32 { n + 2 }"},
                    {path:pair.paths[1],source:"import Rules\npublic func twice(_ n: Int32) -> Int32 { bump(n) * 2 }"},
                ];
                const {roots, ...oldGrant} = selectedPair;
                const switchRoots = {...pair, manifest:pair.manifest.replace('["More","Rules"]','["Rules","More"]')};
                const switched = await describe(switchRoots);
                check(switched.roots.join() === "Rules,More");
                check(JSON.stringify(selectedPair.targets) === JSON.stringify(switched.targets));
                let loads = 0;
                const read = paths => {
                    loads++;
                    check(paths.length === 2 && pairFiles.every((file, i) => file.path === paths[i]));
                    return pairFiles.slice().reverse();
                };
                const post = Worker.prototype.postMessage;
                let sent = 0;
                Worker.prototype.postMessage = function(message, ...rest) {
                    if (message.productRequest?.files) sent++;
                    return post.call(this, message, ...rest);
                };
                try {
                    const changed = structuredClone(selectedPair);
                    changed.targets[1].dependencies = [];
                    for (const stale of [oldGrant, switched, changed, {...selectedPair,roots:[]},
                            {...selectedPair,roots:["More"]}, {...selectedPair,roots:["More","More"]},
                            {...selectedPair,extra:true},{...selectedPair,identity:"foreign"}]) {
                        await refuse(compiler.compileProduct(pair, stale, read));
                        await refuse(compiler.compileProduct(pair, stale, pairFiles));
                    }
                    await refuse(compiler.compileProduct(pair, selectedPair, [pairFiles[1],pairFiles[1]]));
                    await refuse(compiler.compileProduct(pair, selectedPair, [
                        pairFiles[1], {path:"Tests/X.swift",source:"unselected"}]));
                    check(loads === 0 && sent === 0);
                    const transient = structuredClone(selectedPair);
                    const pending = module(pair, transient, read);
                    transient.roots.reverse();
                    const linked = await pending;
                    check(loads === 1 && sent === 1);
                    check(linked.bump(3) === 5 && linked.twice(3) === 10);
                    const other = await module(switchRoots, switched, pairFiles);
                    check(other.bump(-3) === -1 && other.twice(-3) === -2);
                    const single = {...pair, manifest:pair.manifest.replace('["More","Rules"]','["More"]')};
                    const original = await module(single, oldGrant, pairFiles);
                    const explicit = await module(single, {...oldGrant,roots:["More"]}, pairFiles);
                    check(!original.bump && !explicit.bump && original.twice(4) === explicit.twice(4));
                    await refuse(compiler.compileProduct(single, selectedPair, read));
                    await refuse(compiler.compileProduct(single, {...oldGrant,roots:["Rules"]}, read));
                    check(loads === 1 && sent === 4);
                } finally {
                    Worker.prototype.postMessage = post;
                }

                // Selection never grants the editor, a test fixture, or a
                // copied resource as Swift. No loader runs on a stale grant.
                {
                    const root = "Resources/Rules", path = root + "/Message.txt";
                    const copied = {...project, withheldPaths:["Editor.swift"], resourcePaths:[path],
                        manifest:manifest.replace('.target(name: "Rules")',
                            '.target(name: "Rules", path: ".", exclude: ["Editor.swift","Tests","Sources/ScoreApp"], '+
                            'sources: ["Sources/Rules"], resources: [.copy("Resources/Rules")])')};
                    const plan = await describe(copied);
                    check(plan.unassignedPaths.join() === "Editor.swift");
                    check(JSON.stringify(plan.targets) === JSON.stringify(selection.targets));
                    check(JSON.stringify(plan.resources) === JSON.stringify([
                        {target:"Rules",rule:"copy",root,path,destination:"Rules/Message.txt"}
                    ]));
                    let loaded = 0;
                    const grant = () => { loaded++; return files; };
                    const issue = await refuse(compiler.compileProduct(copied, plan, files));
                    check(issue.includes("Rules") && issue.includes(path));
                    const stale = structuredClone(plan);
                    stale.resources[0].destination = "Elsewhere";
                    const changed = await refuse(compiler.compileProduct(copied, stale, grant));
                    check(changed.includes("selections disagree"));
                    await refuse(compiler.compileProduct({...copied,resourcePaths:[path,root + "/New"]}, plan, grant));
                    for (const resourcePaths of [[],[path,path],[path,root + "/message.txt"],
                            [path,root + "/A/../B"],[{path,data:"AA=="}]]) {
                        await refuse(compiler.describeProduct({...copied,resourcePaths}));
                    }
                    const many = Array.from({length:129}, (_, i) => root + "/" + i);
                    const limit = await refuse(compiler.describeProduct({...copied,resourcePaths:many}));
                    check(limit.includes("128") && loaded === 0);
                    const hello = {target:"Rules",path,data:"SGVsbG8="};
                    const valid = {files,resources:[hello]};
                    const misc = [".gitignore", "README", "README:1", "readme", "fr.lproj/Text", "é", "e\u0301"];
                    const more = {...copied, resourcePaths:[...misc,path]};
                    const all = await describe(more);
                    check(all.unclaimedPaths.join() === [".gitignore","README","README:1","e\u0301",
                        "fr.lproj/Text","readme","é"].join());
                    const alias = structuredClone(all);
                    alias.unclaimedPaths[3] = "é";
                    await refuse(compiler.compileProduct(more,alias,grant));
                    await refuse(compiler.compileProduct(more,plan,grant));
                    check(!loaded);
                    const names = Array.from({length:1023}, (_,i) => ".build/"+i);
                    const inventoryProject = {...copied, resourcePaths:[path,...names]};
                    const every = await describe(inventoryProject);
                    check(every.unclaimedPaths.length === names.length);
                    const withCopies = await compiler.compileProduct(inventoryProject,every,(swift,assets) => {
                        check(swift.length === files.length && assets.length === 1 && assets[0].path === path);
                        return valid;
                    });
                    check(withCopies.wasm && withCopies.resources.length === 1,withCopies.diagnostic);
                    const excessive = await refuse(compiler.describeProduct({...inventoryProject,resourcePaths:[...inventoryProject.resourcePaths,"README"]}));
                    check(excessive.includes("1025") && excessive.includes(".build") && excessive.includes("1023"));
                    const hidden = path.replace("Message.txt",".DS_Store");
                    check((await refuse(compiler.describeProduct({...more,resourcePaths:[path,hidden]}))).includes(hidden));
                    const result = await compiler.compileProduct(copied, plan, (sources, copies) => {
                        loaded++;
                        check(sources.join() === files.map(file => file.path).join());
                        check(JSON.stringify(copies) === JSON.stringify(plan.resources));
                        copies[0].path = "stale";
                        return valid;
                    });
                    check(result.wasm && loaded === 1, result.diagnostic);
                    check(JSON.stringify(result.resources) === JSON.stringify([{
                        package:copied.identity,target:"Rules",path:"Rules/Message.txt",data:"SGVsbG8="
                    }]));
                    tap(new WebAssembly.Instance(await WebAssembly.compile(result.wasm)).exports, 2n, 3n);
                    for (const resources of [[],[hello,hello],[{...hello,target:"Specs"}],
                        [{...hello,path:"Rules/Message.txt"}],[{...hello,path:"Editor.swift"}],
                        ...["a","====","ab==","AAB=","a a=","AAAA\n","AAA-"].map(data => [{...hello,data}])]) {
                        const bad = await compiler.compileProduct(copied, plan, {files,resources});
                        check(bad.diagnostic && !bad.wasm && !bad.resources);
                    }
                    const office = {...copied,resourcePaths:[root + "/One/A",root + "/Two/A"]};
                    const two = await describe(office);
                    const one = {target:"Rules",path:office.resourcePaths[0],data:""};
                    const other = {target:"Rules",path:office.resourcePaths[1],data:"AP8="};
                    const packet = (a,b) => compiler.compileProduct(office,two,{files,resources:[b,a]});
                    const success = await packet(one, other);
                    check(success.wasm && success.resources[0].data === "" && success.resources[1].data === "AP8=");
                    check(success.resources.map(r => r.path).join() === "Rules/One/A,Rules/Two/A");
                    const maximum = "A".repeat(2796203) + "=";
                    const full = {...one,data:maximum};
                    check((await packet(full,{...other,data:""})).wasm);
                    check((await refuse(packet(full, other))).includes("2 MiB in total"));
                    check((await refuse(packet({...one,data:maximum.slice(0,-1) + "A"}, other))).includes("file exceeds 2 MiB"));
                    const broken = structuredClone(valid);
                    broken.files[0].source = "public func broken(";
                    const failure = await compiler.compileProduct(copied, plan, broken);
                    check(failure.diagnostic && !failure.resources && !failure.wasm);
                    const restored = await compiler.compileProduct(copied, plan, valid);
                    check(JSON.stringify(restored.resources) === JSON.stringify(result.resources));
                    check(restored.wasm.length === result.wasm.length && restored.wasm.every((v,i) => v === result.wasm[i]));
                    const unselected = {...project,resourcePaths:["Tests/Specs/Data/Zero.bin"],
                        manifest:manifest.replace('name: "Specs", dependencies: ["Rules"]',
                            'name: "Specs", dependencies: ["Rules"], resources: [.copy("Data")]')};
                    const unaffected = await describe(unselected);
                    check(!("resources" in unaffected));
                    tap(await module(unselected, unaffected, files), 1n, 2n);
                }

                // The root and two nested targets must own disjoint files.
                for (const base of [project, app]) {
                    const inventory = [...paths, "Notes/Extra.swift", "Editor.swift"];
                    const rule = '.target(name: "Rules", path: ".", exclude: ["Editor.swift", "Tests", "Sources/ScoreApp"], sources: ["Sources/Rules"])';
                    const nested = {...base, paths:inventory,
                        manifest:base.manifest.replace('.target(name: "Rules")',rule)};
                    const current = await describe(nested);
                    check(current.unassignedPaths.join() === "Editor.swift,Notes/Extra.swift");
                    check(JSON.stringify(current.targets) === JSON.stringify(selection.targets));
                    tap(await module(nested, current, files), 8n, 9n);
                    const {unassignedPaths, ...missing} = current;
                    for (const stale of [missing,{...current,unassignedPaths:[]},
                            {...current,unassignedPaths:unassignedPaths.slice().reverse()}]) {
                        await refuse(compiler.compileProduct(nested, stale, files));
                    }
                    await refuse(compiler.compileProduct(nested, current,
                        [...files,{path:"Editor.swift",source:""}]));
                    await refuse(compiler.compileProduct({...nested, paths:inventory.filter(p => p !== "Notes/Extra.swift")},
                        current, files));
                    const issue = await refuse(compiler.describeProduct({...nested,
                        manifest:nested.manifest.replace("Editor.swift", "Missing.swift")}));
                    check(issue.includes("Rules") && issue.includes("Missing.swift"), issue);
                }

                // The app entry chooses the launch screen. A local view used
                // only by a preview must still have a valid body.
                const launch = 'import SwiftUI\n@main struct Book: App {\n' +
                    '    var body: some Scene { WindowGroup { Page() } }\n}';
                const book = 'import SwiftUI\nstruct Page: View { var body: some View { Text("Launch") } }\n' +
                    'struct Sample: View { var body: some View { Text("Preview") } }';
                const companion = '\n#Preview("Sample") { Sample() }';
                const parts = [
                    {path:"Sources/Screen/Views.swift", source:book + companion},
                    {path:"Sources/Screen/App.swift", source:launch},
                    {path:"Sources/Screen/Native.swift", source:"#if os(iOS)\nimport UIKit\n#endif"},
                ];
                const split = {...project, paths:parts.map(f => f.path), manifest:header +
                    'let package = Package(name:"Book",products:[.executable(name:"Points",targets:["Screen"])],' +
                    'targets:[.executableTarget(name:"Screen")])'};
                const screen = await describe(split);
                const shown = await module(split, screen, parts);
                const launchText = new TextDecoder().decode(new Uint8Array(shown.memory.buffer,16384,shown.ftls_plan3()));
                check(launchText.includes("Launch") && !launchText.includes("Preview"));
                const a = await compiler.compileProduct(split, screen, parts);
                parts[0].source = book.replace("Preview", "Other");
                parts[1].source = launch + companion;
                const b = await compiler.compileProduct(split, screen, parts.slice().reverse());
                check(a.wasm && b.wasm && a.wasm.length === b.wasm.length && a.wasm.every((v,i) => b.wasm[i] === v));
                parts[0].source = book.replace('Text("Preview")', "Bad()");
                check((await refuse(compiler.compileProduct(split, screen, parts))).includes("Views.swift:3:"));
                parts[0].source = book;
                parts[1].source = launch + companion.replace("Sample()", "Missing()");
                check((await refuse(compiler.compileProduct(split, screen, parts))).includes("App.swift:5:"));
                parts[1].source = launch + companion;
                const afterRefusal = await compiler.compileProduct(split, screen, parts);
                check(a.wasm.length === afterRefusal.wasm.length && a.wasm.every((v,i) => afterRefusal.wasm[i] === v));

                // Same root, order and paths. Only the direct edge changes.
                const inputs = [
                    {path:"Sources/Base/F.swift", source:"public func base(_ n: Int32) -> Int32 { n + 2 }"},
                    {path:"Sources/Rules/F.swift", source:"import Base\npublic func scale(_ n: Int32) -> Int32 { base(n) * 3 }"},
                    {path:"Sources/Run/F.swift", source:"import Rules\npublic func result(_ n: Int32) -> Int32 { scale(n) - 1 }"},
                ];
                const library = {...project, output:"library", paths:inputs.map(f => f.path),
                    manifest:header + 'let package = Package(name:"Board", products:[' +
                        '.library(name:"Points", targets:["Run"])], targets:[' +
                        '.target(name:"Base"),.target(name:"Rules", dependencies:["Base"]),' +
                        '.target(name:"Run", dependencies:["Rules"])])'};
                const indirect = await describe(library);
                const direct = {...library, manifest:library.manifest.replace('["Rules"]','["Rules","Base"]')};
                const both = await describe(direct);
                check(both.targets[2].dependencies.join() === "Rules,Base");
                const stale = await refuse(compiler.compileProduct(direct, indirect, inputs));
                check(stale.includes("selections disagree"), stale);
                const lib = await module(library, indirect, inputs);
                check(Object.keys(lib).join() === "result" && lib.result(4) === 17 && lib.result(-2) === -1);
                check((await module(direct, both, inputs)).result(8) === 29);

                const report = [
                    {path:"Sources/ScoreApp/main.swift", source:
                        'import Rules\nprint("Points 🧮")\nprint(score(-5))\nprint(score(2))'},
                    {path:"Sources/Rules/Rule.swift", source:"public func score(_ a: Int) -> Int { a * 3 + 1 }"},
                ];
                const tool = {...project, output:"command",
                    paths:["Tests/Specs/Test.swift", ...report.map(file => file.path)]};
                const command = await describe(tool);
                check(command.output === "command");
                await refuse(compiler.compileProduct(tool, {...command,output:"snapshot"}, report));
                const product = await compiler.compileProduct(tool, command, report);
                check(product.wasm, product.diagnostic);
                const image = await WebAssembly.compile(product.wasm);
                const imports = WebAssembly.Module.imports(image);
                check(imports.length === 1 && imports[0].module === "wasi_snapshot_preview1" &&
                      imports[0].name === "fd_write" && imports[0].kind === "function");
                const stdout = [];
                function write(fd, ptr, count, out) {
                    const data = new DataView(guest.memory.buffer);
                    check(fd === 1 && count === 1 && data.byteLength === 65536);
                    const start = data.getUint32(ptr,true), n = Math.min(2,data.getUint32(ptr+4,true));
                    check(n > 0 && stdout.length + n <= 65504);
                    stdout.push(...new Uint8Array(data.buffer,start,n));
                    data.setUint32(out,n,true);
                    return 0;
                }
                const guest = new WebAssembly.Instance(image,{wasi_snapshot_preview1:{fd_write:write}}).exports;
                check(Object.keys(guest).join() === "memory,_start");
                guest._start();
                check(new TextDecoder("utf-8",{fatal:true}).decode(Uint8Array.from(stdout)) === "Points 🧮\n-14\n7\n");
                report[0].source = "import Rules\n";
                const silent = await compiler.compileProduct(tool, command, report);
                check(silent.wasm, silent.diagnostic);
                check(!("commandStatusOffset" in silent) && !("commandStatusOffset" in product));
                const quietModule = await WebAssembly.compile(silent.wasm);
                check(WebAssembly.Module.imports(quietModule).length === 0);
                new WebAssembly.Instance(quietModule).exports._start();
                report[0].source += "\nprint(CommandLine.arguments.count)";
                check((await refuse(compiler.compileProduct(tool, command, report))).includes("main.swift"));

                const text = 'print("Name?")\nif let name = readLine() {\n' +
                    '    print("Hello" + ", " + name + "!")\n} else { print("No name") }';
                report[0].source = text;
                const answer = await compiler.compileProduct(tool, command, report);
                check(answer.wasm, answer.diagnostic);
                const greet = await WebAssembly.compile(answer.wasm);
                const status = answer.commandStatusOffset;
                check(Number.isInteger(status) && status >= 0);
                check(WebAssembly.Module.imports(greet).map(i => i.name).join() === "fd_write,fd_read");
                for (const [input,expected,limit] of [
                    ["","No name"], ["\n","Hello, !"], ["李🌲\r\n","Hello, 李🌲!"], ["Ada","Hello, Ada!"],
                    ["x".repeat(196609), "", 1], ["x".repeat(65503), "", 2],
                ]) {
                    const bytes = new TextEncoder().encode(input);
                    const result = [];
                    let cursor = 0;
                    function io(fd,ptr,n,out) {
                        const d = new DataView(instance.memory.buffer);
                        check(n === 1 && d.byteLength === 14*65536);
                        const pos = d.getUint32(ptr,true), len = d.getUint32(ptr+4,true);
                        check(len > 0);
                        let count = 1;
                        if (fd === 0) {
                            if (!cursor) check(new TextDecoder().decode(Uint8Array.from(result)) === "Name?\n");
                            if (cursor === bytes.length) count = 0;
                            else d.setUint8(pos,bytes[cursor++]);
                        } else {
                            check(fd === 1 && result.length < 65504);
                            result.push(d.getUint8(pos));
                        }
                        d.setUint32(out,count,true);
                        return 0;
                    }
                    const instance = new WebAssembly.Instance(greet,{wasi_snapshot_preview1:{fd_write:io,fd_read:io}}).exports;
                    const memory = new Uint8Array(instance.memory.buffer);
                    check(memory[status] === 0);
                    if (limit) {
                        let failure;
                        try { instance._start(); } catch (error) { failure = error; }
                        check(failure instanceof WebAssembly.RuntimeError && memory[status] === limit);
                        check(new TextDecoder().decode(Uint8Array.from(result)) === "Name?\n");
                        continue;
                    }
                    instance._start();
                    check(new TextDecoder("utf-8",{fatal:true}).decode(Uint8Array.from(result)) === "Name?\n"+expected+"\n");
                }

                // Imported text has the same Swift type as a literal. Keep the
                // resource and the runnable program in one host-owned result.
                const path = "Sources/Rules/Labels/Title.txt";
                const labels = {...tool, resourcePaths:[path], manifest:manifest.replace(
                    '.target(name: "Rules")', '.target(name: "Rules", resources: [.copy("Labels")])')};
                const labelSelection = await describe(labels);
                const filesFor = source => [
                    {path:report[0].path, source:"import Rules\n" + source},
                    {path:report[1].path, source:
                        'import Foundation\npublic enum Title {\n' +
                        '    public static var label: String {\n' +
                        '        guard let url = Bundle.module.url(forResource: "Title", withExtension: "txt", subdirectory: "Labels"),\n' +
                        '              let value = try? String(contentsOf: url, encoding: .utf8) else { return "Empty" }\n' +
                        '        return value\n    }\n}'}
                ];
                let active;
                async function updateLabel(data, source = 'print(Title.label)', inputs = filesFor(source)) {
                    const candidate = await compiler.compileProduct(labels, labelSelection, {
                        files:inputs, resources:[{target:"Rules", path, data}]
                    });
                    if (candidate.diagnostic) {
                        check(!candidate.wasm && !candidate.resources);
                        return candidate.diagnostic;
                    }
                    const next = await WebAssembly.compile(candidate.wasm);
                    check(candidate.resources.length === 1 && candidate.resources[0].data === data);
                    active = {next, files:candidate.resources};
                }
                function verifyLabel(data, value) {
                    check(active.files[0].data === data);
                    const output = [];
                    function emit(fd,p,n,out) {
                        check(fd === 1 && n === 1);
                        const view = new DataView(memory.buffer);
                        const start = view.getUint32(p,true), size = view.getUint32(p+4,true);
                        output.push(...new Uint8Array(memory.buffer,start,size));
                        view.setUint32(out,size,true);
                        return 0;
                    }
                    const {memory,_start} = new WebAssembly.Instance(active.next,
                        {wasi_snapshot_preview1:{fd_write:emit}}).exports;
                    _start();
                    check(new TextDecoder("utf-8",{fatal:true}).decode(Uint8Array.from(output)) === value+"\n");
                }
                check(!await updateLabel("T25l"));
                verifyLabel("T25l","One");
                check((await updateLabel("VHdv","print(Title.missing)")).includes("main.swift"));
                verifyLabel("T25l","One");
                check(!await updateLabel("VHdv"));
                verifyLabel("VHdv","Two");
                check(!await updateLabel("/w=="));
                verifyLabel("/w==","Empty");
                const local = filesFor("print(Title.label)");
                local[1].source = "// Resource provider\nimport Swift\n" + local[1].source;
                check(!await updateLabel("T25l",undefined,local));
                verifyLabel("T25l","One");
                local[0].source = "enum Title { static var label: Int { 7 } }\nprint(Title.label)";
                check(!await updateLabel("T25l",undefined,local));
                verifyLabel("T25l","7");
                local[0].source = "import Rules\n" + local[0].source;
                const conflict = await updateLabel("VHdv",undefined,local);
                check(conflict.includes("Rules") && conflict.includes("Title"));
                verifyLabel("T25l","7");
            } finally { compiler.close(); }
        }, project);
        console.log("Product descriptions, direct edges, linked library, snapshot edits and recovery passed.");
        await require("./swatches.cjs")(page);
        await require("./notebook.cjs")(page);
        assert.deepEqual(shared, [{name:"ready", type:2, value:0}, {name:"score", type:1, value:9}]);
        console.log("Shared view, typed slots, checked migration and failed edits passed.");
        await page.evaluate(async () => {
            const {FTLSCompiler} = await import("/compiler.js");
            const compiler = new FTLSCompiler();
            function check(value) { if (!value) throw Error("invalid FTV3 snapshot"); }
            const source = String.raw`import SwiftUI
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
        ZStack(alignment: .topLeading) {
            Text("Score \(count) \(ready ? "yes" : "no")")
                .foregroundColor(Color(red: 0.2, green: 0.4, blue: 0.5))
                .padding(.top, 16)
                .frame(width: 240, height: 180, alignment: .top)
            if ready {
                Text(verbatim: "Done")
            } else {
                Text(verbatim: "Wait")
            }
            Button("Next") { count += 1; ready = !ready }
        }
    }
}`;
            async function snapshot(text, fuel = 8) {
                const {wasm,diagnostic} = await compiler.compile(text,{sharedView:3,fuel});
                if (diagnostic) throw Error(diagnostic);
                const mod = await WebAssembly.compile(wasm);
                check(WebAssembly.Module.imports(mod).length === 0);
                const g = new WebAssembly.Instance(mod).exports;
                const b = new DataView(g.memory.buffer);
                check(b.byteLength === 65536 && b.getUint32(0) === 0x46545333);
                const word = p => b.getUint32(p,true);
                const half = p => b.getUint16(p,true);
                const cell = p => b.getBigUint64(p,true);
                const put = (p,n) => b.setBigUint64(p,BigInt(n),true);
                const decoder = new TextDecoder("utf-8",{fatal:true});
                const string = (p,n) => decoder.decode(new Uint8Array(b.buffer,p,n));
                function records() {
                    const n = g.ftls_plan3();
                    check(n >= 16 && n <= 49152 && word(16384) === 0x33565446 && word(16392) === n);
                    let p = 16400;
                    const records = [];
                    for (let i=0; i<half(16390); ++i) {
                        const op = b.getUint8(p), arity = b.getUint8(p+1), length = half(p+2), id = cell(p+4);
                        p += 12;
                        const args = Array.from({length:arity}, (_,j) => cell(p+j*8));
                        p += arity*8;
                        records.push({op,id,args,text:string(p,length)});
                        p += length;
                    }
                    check(p === 16384+n);
                    return records;
                }
                // These import-free guests have the type section first.
                // Only 3.3 and later declare a private () -> () validator.
                const types = [0x60,0,1,0x7f, 0x60,1,0x7f,1,0x7f];
                if (half(4) >= 3) types.push(0x60,0,0);
                check(wasm[8] === 1 && wasm[9] === types.length+1 && wasm[10] === (half(4)>=3 ? 3 : 2));
                check(types.every((byte,i)=>wasm[11+i] === byte));
                check(Object.keys(g).length === 2 + b.getUint8(10));
                return {records, g, b, word, half, cell, put, string};
            }
            async function compile(text, fuel) {
                const view = await snapshot(text, fuel);
                const {g, b, word, half, cell, put, string} = view;
                check(Object.keys(g).join() === "memory,ftls_plan3,ftls_action3_0");
                check(half(4) === 0 && half(6) === 71 && word(8) === 0x05010002);
                check(string(16,5) === "Probe" && b.getUint8(21) === 1 && string(33,5) === "count");
                check(b.getUint8(38) === 2 && string(50,5) === "ready");
                check(word(55) !== 0 && word(59) === 3 && b.getUint8(63) === 1);
                function render() {
                    const records = view.records();
                    const find = op => records.find(r=>r.op===op);
                    check(find(0).text === "Probe" && find(17).args[0] === 1n);
                    check(find(25).id === find(4).id && find(25).args[0] === 5n);
                    check(find(6).id === find(9).id && find(8).args[0] === cell(8192));
                    const choice = records.findIndex(r=>r.op===21);
                    check(find(21).args[0] === cell(8200));
                    check(records.slice(choice+1,choice+3).every(r=>r.op===7 && r.id===find(6).id));
                    check(records[choice+(cell(8200) ? 1 : 2)].text === (cell(8200) ? "yes" : "no"));
                    check(find(22).args.length === 4 && find(24).args[0] === 1n && find(23).args[4] === 3n);
                    check(find(18).id === find(19).id && find(18).id === find(20).id);
                    check(find(18).args[0] === cell(8200));
                    const arm = records.slice(records.indexOf(find(18)),records.indexOf(find(20))+1);
                    check(arm.map(r=>r.op).join() === (cell(8200) ? "18,5,19,20" : "18,19,5,20"));
                    check(find(5).text === (cell(8200) ? "Done" : "Wait"));
                    check(find(12).args[0] === BigInt(word(55)));
                    return [find(12).id,find(5).id];
                }
                return {render, g, put, cell};
            }
            async function testBranches() {
                const single = 'if outer { Text("A") }';
                const chain = single + ' else if inner { Text("B") } else { Text("C") }';
                const nested = 'if outer { if inner { Text("A") } else { Text("B") } }' +
                    ' else { if inner { Text("C") } else { Text("D") } }';
                async function run(body, expected) {
                    const {put, records, half} = await snapshot(`import SwiftUI
                        struct Paths: View {
                            @State private var outer = false
                            @State private var inner = false
                            var body: some View {
                                VStack {
                                    ${body}
                                    Text("tail")
                                }
                            }
                        }`);
                    const ids = new Map();
                    for (const [outer, inner] of [[1,1],[1,0],[0,1],[0,0]]) {
                        put(8192,outer);
                        put(8200,inner);
                        const frame = records();
                        check(half(4) === 0 && half(16388) === 0);
                        let index = 0;
                        function read(op) {
                            const record = frame[index++];
                            check(record?.op === op && record.id !== 0n);
                            return record;
                        }
                        function site(key, record) {
                            if (ids.has(key)) check(ids.get(key) === record.id);
                            ids.set(key, record.id);
                        }
                        function text(label) {
                            const record = read(5);
                            check(record.text === label);
                            site(label, record);
                        }
                        function branch(key, flag, yes, no) {
                            const start = read(18);
                            site(key, start);
                            check(start.args[0] === BigInt(flag));
                            if (flag) yes();
                            check(read(19).id === start.id);
                            if (!flag) no();
                            check(read(20).id === start.id);
                        }
                        site("screen", read(0));
                        const stack = read(3);
                        site("stack", stack);
                        expected(branch, text, outer, inner);
                        text("tail");
                        check(read(4).id === stack.id && index === frame.length);
                    }
                    check(new Set(ids.values()).size === ids.size);
                    return ids;
                }
                await run(single, (branch,text,x) =>
                    branch("outer", x, () => text("A"), () => {}));
                await run(chain, (branch,text,x,y) =>
                    branch("outer", x, () => text("A"), () =>
                        branch("else-if", y, () => text("B"), () => text("C"))));

                // Insert a sibling in each arm in turn. Even structural edits
                // inside that arm must leave all other paths intact.
                function paths(edited) {
                    return (branch,text,x,y) => {
                        function leaf(label) {
                            if (edited === label) text("extra");
                            text(label);
                        }
                        branch("outer", x,
                            () => branch("first", y, () => leaf("A"), () => leaf("B")),
                            () => branch("second", y, () => leaf("C"), () => leaf("D")));
                    };
                }
                const original = await run(nested, paths());
                for (const label of "ABCD") {
                    const target = 'Text("' + label + '")';
                    const edited = await run(nested.replace(target, 'Text("extra")\n' + target), paths(label));
                    for (const [key, id] of original) if (key !== label) check(edited.get(key) === id);
                }
            }
            async function testShapes() {
                const {records, half, put} = await snapshot(`import SwiftUI
                    extension View {
                        @ViewBuilder func compactTitle() -> some View {
                            if #available(iOS 17.0, macOS 14.0, *) {
                                toolbarTitleDisplayMode(.inline)
                            } else { self }
                        }
                    }
                    struct Palette: View {
                        @State private var ready = false
                        private let ink = Color(red: 0.11, green: 0.10, blue: 0.13, opacity: 0.5)
                        var body: some View {
                            VStack {
                                if ready {
                                    Rectangle().fill(ink)
                                    RoundedRectangle(cornerRadius: 10).fill(Color.clear)
                                    Circle().fill(Color.white.opacity(0.78))
                                    Capsule().fill(ink.opacity(0.5))
                                    Ellipse().fill(Color.black)
                                    Text("On").compactTitle().background(ink).defaultScrollAnchor(.bottomTrailing)
                                }
                            }
                        }
                    }`);
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                const ink = [0.11,0.10,0.13,0.5];
                const colors = [ink,[0,0,0,0],[1,1,1,0.78],[0.11,0.10,0.13,0.25],[0,0,0,1]];
                for (const visible of [0,1,0]) {
                    put(8192,visible);
                    const frame = records();
                    check(half(4) === 1 && half(16388) === 1);
                    const ops = frame.filter(r => r.op >= 28);
                    check(ops.length === (visible ? 13 : 0));
                    if (!visible) continue;
                    for (const [kind, color] of colors.entries()) {
                        const shape = ops[kind*2], fill = ops[kind*2+1];
                        check(shape.op === 28 && shape.args.join() === [BigInt(kind), bits(kind === 1 ? 10 : 0)].join());
                        check(fill.op === 29 && fill.id === shape.id && fill.args.join() === color.map(bits).join());
                    }
                    const text = frame.find(r => r.op === 5);
                    check(ops.slice(10).every(r => r.id === text.id && !r.text));
                    check(ops[10].op === 56 && ops[10].args.join() === "1");
                    check(ops[11].op === 30 && ops[11].args.join() === ink.map(bits).join());
                    check(ops[12].op === 57 && ops[12].args.join() === "8");
                }
            }
            async function testMultilineAlignment() {
                for (const [index,name] of ["leading","center","trailing"].entries()) {
                    const view = await snapshot(`import SwiftUI
                    struct Card: View {
                        @State private var shown = false
                        var body: some View {
                            VStack {
                                if shown {
                                    Text("No more moves left.").font(.subheadline).multilineTextAlignment(.${name})
                                        .foregroundColor(Color(red: 0.38, green: 0.31, blue: 0.23))
                                }
                                Button("Show") { shown = true }
                            }
                        }
                    }`);
                    check(view.half(4)===6 && !view.records().some(r=>r.op===42) && view.half(16388)===6);
                    check(view.g.ftls_action3_0()===1);
                    view.put(8192,view.cell(8448));
                    const f=view.records(), p=f.findIndex(r=>r.op===42);
                    check(p>0 && f[p-1].op===10 && f[p+1].op===22);
                    check(f[p].args.length===1 && f[p].args[0]===BigInt(index) && f[p].text==="");
                    check(f[p-1].id===f[p].id && f[p+1].id===f[p].id);
                }
            }

            async function testRowSearches() {
                const source=String.raw`import SwiftUI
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
                }`;
                const view=await snapshot(source,512);
                function fill(v,rows,query) {
                    for (const [slot,base] of [[8192,9216],[8448,12800]]) {
                        v.put(slot,rows.length);
                        v.put(slot+8,query>>>0);
                        new Uint8Array(v.b.buffer,base,2048).fill(0);
                        rows.forEach((row,i)=>row.forEach((value,j)=>v.put(base+64*i+8*j,value>>>0)));
                    }
                }
                const ids=new Map();
                function draw(rows,query,expected,won) {
                    fill(view,rows,query);
                    const before=new Uint8Array(view.b.buffer,0,16384).slice();
                    const frame=view.records(), numbers=frame.filter(r=>r.op===8);
                    check(before.every((x,i)=>view.b.getUint8(i)===x));
                    check(view.half(4)===2 && view.half(16388)===2);
                    check(numbers.map(r=>BigInt.asIntN(32,r.args[0])).join()===expected.join());
                    check(frame.some(r=>r.text==="Won")===won);
                    rows.forEach(([key],i)=>{
                        const id=numbers[i+1].id;
                        if (ids.has(key)) check(ids.get(key)===id);
                        ids.set(key,id);
                    });
                }
                const a=[-4,1,2,2048,0], b=[7,0,0,2,0], c=[3,1,2,4,0];
                draw([],1,[0,0],false);
                draw([a,b,c],1,[2048,2048,2,4,2],true);
                draw([c,b,a],1,[4,4,2,2048,2],true);
                draw([[3,1,2,4,1],b,a],1,[2048,4,2,2048,2],true);
                draw([c,b],-1,[0,4,2,2],false);
                // Two validated rows, two rendered rows, three searches.
                // Moving the first two matches later costs one extra visit.
                const tight=await snapshot(source,9);
                fill(tight,[a,b],1);
                check(tight.records().some(r=>r.text==="Won"));
                fill(tight,[b,a],1);
                let trapped=false;
                try { tight.g.ftls_plan3(); } catch(e) { trapped=e instanceof WebAssembly.RuntimeError; }
                check(trapped);
                fill(tight,[a,b],1);
                check(tight.records().some(r=>r.text==="Won"));

                // A contains search inside an outer arm selects a nested
                // first search. The following origin search must always
                // restart at the beginning, even when both arms were skipped.
                const nested = source
                    .replace("var selected = 0","var expanded = false")
                    .replace(String.raw`Text("Value \(value(at: selected, 2))")`, "if expanded {")
                    .replace('Text("Won")',String.raw`Text("Won \(value(at: 1, 2))")`)
                    .replace(String.raw`ForEach(tiles) { tile in Text("Tile \(tile.value)") }`,
                             '} else { Text("Hidden") }');
                const branches = await snapshot(nested,8);
                let originID;
                function verifyNested(v, rows, expanded, expected) {
                    fill(v,rows,expanded);
                    const frame=v.records(), ints=frame.filter(r=>r.op===8);
                    check(ints.map(r=>BigInt.asIntN(32,r.args[0])).join()===expected.join());
                    check(frame.some(r=>r.text==="Hidden")===!expanded);
                    const last=ints[ints.length-1].id;
                    if(originID!==undefined) check(last===originID);
                    originID=last;
                }
                verifyNested(branches,[a,b],1,[2048,2]);
                verifyNested(branches,[b,a],1,[2048,2]);
                verifyNested(branches,[c,b],1,[2]);
                verifyNested(branches,[a,b],0,[2]);
                verifyNested(branches,[],1,[0]);
                // Entry + two validated rows + one origin visit. No fuel
                // remains for either search in the inactive outer arm.
                const limited=await snapshot(nested,4);
                verifyNested(limited,[b,a],0,[2]);
                fill(limited,[b,a],1);
                let exhausted=false;
                try { limited.g.ftls_plan3(); } catch(e) { exhausted=e instanceof WebAssembly.RuntimeError; }
                check(exhausted);
                verifyNested(limited,[b,a],0,[2]);
            }

            async function testTileEffects() {
                const source = String.raw`import SwiftUI
                import Isomer
                import Observation

                enum Direction { case up, down, left, right }
                struct Tile: Identifiable {
                    let id: Int
                    var entering: Direction? = nil
                }
                struct Board: View {
                    @State private var tiles: [Tile] = []
                    var body: some View {
                        ZStack {
                            ForEach(tiles) { tile in
                                Text("Tile")
                                    .scaleEffect(tile.entering == nil ? 1 : 0.6)
                                    .opacity(tile.entering != nil ? 0.4 : 1)
                                    .offset(x: 24, y: 74)
                            }
                        }
                    }
                }`;
                const {put,half,records,b,g} = await snapshot(source,512);
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                const ids = new Map();
                check(half(4)===6 && !records().some(r=>r.op===39 || r.op===37) && half(16388)===6);
                function render(rows) {
                    for (const [slot,base] of [[8192,9216],[8448,12800]]) {
                        put(slot,rows.length);
                        rows.forEach(([key,tag],i)=>{
                            put(base+64*i,key>>>0);
                            put(base+64*i+8,tag);
                        });
                    }
                    const frame=records();
                    const effects=frame.filter(r=>r.op===39 || r.op===37);
                    check(effects.length===2*rows.length);
                    rows.forEach(([key,tag],i)=>{
                        const scale=effects[i*2], alpha=effects[i*2+1], start=frame.indexOf(scale);
                        check(scale.op===39 && alpha.op===37 && frame[start+1]===alpha && frame[start+2].op===38);
                        check(frame.slice(start-1,start+3).every(r=>r.id===scale.id));
                        check(BigInt.asIntN(32,scale.id)===BigInt(key));
                        if(ids.has(key)) check(ids.get(key)===scale.id);
                        ids.set(key,scale.id);
                        check([scale,alpha].every(r=>r.args.length===1 && r.text===""));
                        check(scale.args[0]===bits(tag ? 0.6 : 1) && alpha.args[0]===bits(tag ? 0.4 : 1));
                    });
                }
                const tiles=[[-7,0],[1,1],[2,2],[3,3],[23,4]];
                render(tiles);
                render(tiles.slice().reverse().map(([id,tag])=>[id,(tag+1)%5]));
                put(9224,5);
                const before=new Uint8Array(b.buffer).slice();
                let refused=false;
                try { g.ftls_plan3(); } catch(e) { refused=e instanceof WebAssembly.RuntimeError; }
                check(refused && before.every((v,i)=>b.getUint8(i)===v));
                render(tiles);
                for (const modifier of [".opacity(0)",".scaleEffect(16)"]) {
                    const hidden=await snapshot(`import SwiftUI
                    struct Card: View {
                        @State private var shown = false
                        var body: some View {
                            VStack {
                                if shown { Text("Hidden")${modifier} }
                                Text("Board")
                            }
                        }
                    }`);
                    check(hidden.half(4)===6 && hidden.records().every(r=>r.op!==37 && r.op!==39));
                    check(hidden.half(16388)===6);
                }
            }

            async function testClipAndShadow() {
                const source = String.raw`import SwiftUI
                import Isomer
                import Observation

                struct Layers: View {
                    @State private var shown = false
                    var body: some View {
                        ZStack(alignment: .topLeading) {
                            ZStack {
                                Rectangle().fill(Color.white)
                                Text("Board")
                            }
                            .frame(width: 288, height: 288)
                            .cornerRadius(10)
                            if shown {
                                VStack(spacing: 10) {
                                    Text("Game over")
                                    Text("No more moves left.")
                                }
                                .padding(20)
                                .frame(width: 240)
                                .background(Color(red: 0.97, green: 0.94, blue: 0.87))
                                .cornerRadius(16)
                                .shadow(radius: 8)
                                .offset(x: 24, y: 74)
                            }
                            Button("Show") { shown = true }
                        }
                    }
                }`;
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                let ids;
                for (const [pair, expected] of [
                    [".cornerRadius(16).shadow(radius: 8)", [[35,16],[36,8]]],
                    [".shadow(radius: 8).cornerRadius(16)", [[36,8],[35,16]]],
                    [".cornerRadius(0).shadow(radius: 0)", [[35,0],[36,0]]],
                    [".cornerRadius(65536).shadow(radius: 0.25)", [[35,65536],[36,0.25]]]
                ]) {
                    const view = await snapshot(source.replace(/\.cornerRadius\(16\)\s*\.shadow\(radius: 8\)/, pair),512);
                    const {half,records,g,cell,put}=view;
                    const hidden = records();
                    check(half(4)===6 && half(16388)===6);
                    check(hidden.filter(r=>r.op===35 || r.op===36).length===1);
                    check(g.ftls_action3_0()===1 && cell(8192)===0n && cell(8448)===1n);
                    put(8192,cell(8448));
                    const frame=records();
                    const effects=frame.filter(r=>r.op===35 || r.op===36);
                    check(effects.length===3 && half(16388)===6);
                    for (const [i,[op,radius]] of [[35,10],...expected].entries()) {
                        const r=effects[i];
                        check(r.op===op && r.text==="" && r.args.length===1 && r.args[0]===bits(radius));
                    }
                    const board=frame.indexOf(effects[0]), card=frame.indexOf(effects[1]);
                    check(frame[board-1].op===23 && frame[board-1].id===effects[0].id);
                    check(frame[card-1].op===30 && frame[card+2].op===38);
                    check(frame.slice(card-1,card+3).every(r=>r.id===effects[1].id));
                    check(effects[0].id!==effects[1].id && hidden.find(r=>r.op===35).id===effects[0].id);
                    const current=frame.map(r=>r.id).join();
                    if (ids) check(current===ids);
                    ids=current;
                }
                // A modifier on an inactive branch still requires minor 6.
                const cardOnly=source.replace(".cornerRadius(10)","");
                const v=await snapshot(cardOnly,512);
                check(v.half(4)===6 && !v.records().some(r=>r.op===35 || r.op===36) && v.half(16388)===6);
                for(const bad of [".cornerRadius(-1)", ".shadow(radius: 65537)", ".shadow(8)"]) {
                    const r=await compiler.compile(source.replace(".shadow(radius: 8)",bad),{sharedView:3});
                    check(r.diagnostic && !r.wasm);
                }
            }
            async function testPartitions() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const guest = await snapshot(source,512);
                const {b,half,records,put} = guest;
                check(half(4)===2);
                const ids = new Map();
                function fill(rows) {
                    for (const [slot,base] of [[8192,9216],[8448,12800]]) {
                        put(slot,rows.length);
                        for (let i=0;i<32;i++) {
                            const [key,active,marked] = rows[i]??[0,0,0];
                            put(base+64*i,key>>>0);
                            put(base+64*i+8,active);
                            put(base+64*i+16,marked);
                        }
                    }
                }
                function render(rows) {
                    fill(rows);
                    const before = new Uint8Array(b.buffer,0,16384).slice();
                    const frame = records();
                    check(before.every((v,i)=>v===b.getUint8(i)));
                    const keys = frame.filter(r=>r.op===8);
                    check(keys.length===rows.length*2);
                    for (const [pass,field,first] of [[0,1,1],[1,2,0]]) {
                        const order = rows.filter(r=>r[field]===first).concat(rows.filter(r=>r[field]!==first));
                        for (let i=0;i<rows.length;i++) {
                            const key = order[i][0];
                            const record = keys[i+pass*rows.length];
                            check(Number(BigInt.asIntN(32,record.args[0]))===key);
                            check(Number(BigInt.asIntN(32,record.id))===key);
                            const name = pass+"/"+key;
                            if (ids.has(name)) check(ids.get(name)===record.id);
                            ids.set(name,record.id);
                        }
                    }
                    check(new Set(ids.values()).size===ids.size);
                }
                render([]);
                const rows = Array.from({length:32},(_,i)=>[i===0?-2147483648:i===31?2147483647:i-16,i%2,(i>>1)%2]);
                render(rows);
                render(rows.slice().reverse().map(([k,a,m])=>[k,1-a,1-m]));
                render(rows.map(([k])=>[k,0,1]));
                render(rows.map(([k])=>[k,1,0]));
                for (const bad of [[[7,0,1],[7,1,0]],[[1,2,0]],[[1,0,2]]]) {
                    fill(bad);
                    const before = new Uint8Array(b.buffer).slice();
                    let trapped = false;
                    try { records(); } catch(e) { trapped = e instanceof WebAssembly.RuntimeError; }
                    check(trapped && before.every((v,i)=>v===b.getUint8(i)));
                    render(rows);
                }
                render([]);
            }
            async function testLiteralRanges() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const ids = new Map();
                const buffer = new DataView(new ArrayBuffer(8));
                function number(bits) {
                    buffer.setBigUint64(0,bits);
                    return buffer.getFloat64(0);
                }
                for (const [lo,hi] of [[0,16],[-3,12],[2,16],[0,16]]) {
                    const guest = await snapshot(source.replace("0..<16",lo+"..<"+hi),512);
                    const records = guest.records();
                    const offsets = records.filter(r=>r.op===38);
                    check(offsets.length===hi-lo && guest.half(4)===3);
                    const shapes = records.filter(r=>r.op===28);
                    check(shapes.length===offsets.length);
                    for (const [i,r] of offsets.entries()) {
                        const key = lo+i;
                        check(r.id===shapes[i].id);
                        check(number(r.args[0])===8+(key%4)*70);
                        check(number(r.args[1])===8+Math.trunc(key/4)*70);
                        if (ids.has(key)) check(ids.get(key)===r.id);
                        ids.set(key,r.id);
                    }
                    const text = records.find(r=>r.op===6);
                    if (ids.has("after")) check(ids.get("after")===text.id);
                    ids.set("after",text.id);
                    check(new Set(ids.values()).size===ids.size);
                }
            }
            async function testTextStyles() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                const v = await snapshot(source,512);
                check(v.half(4)===6);
                let ids;
                for (const value of [-2147483648,4,5,127,128,1023,1024,2147483647,0]) {
                    for (const p of [8192,8448]) v.put(p,value>>>0);
                    const frame = v.records();
                    check(v.half(16388)===6);
                    check(frame.map(r=>r.op).join()==="0,3,5,10,40,22,6,8,9,41,22,5,40,4");
                    const current = frame.map(r=>r.id).join();
                    if (ids) check(current===ids);
                    ids = current;
                    for (const [i,owner] of [[3,2],[4,2],[5,2],[9,8],[10,8],[12,11]]) {
                        check(frame[i].id===frame[owner].id);
                    }
                    check(frame[3].args[0]===10n && frame[4].args[0]===1n && frame[12].args[0]===0n);
                    const size = value<128 ? 28 : value<1024 ? 23 : 18;
                    check(frame[9].args.join()===[bits(size),2n,1n].join());
                    const color = value<=4 ? [0.45,0.38,0.31,1] : [1,1,1,1];
                    check(frame[10].args.join()===color.map(bits).join());
                }
                const simple = source.slice(0,source.indexOf("VStack"))+'Text("X").font(.system(size: SIZE))\n}\n}';
                for (const n of [0,65536]) {
                    const guest = await snapshot(simple.replace("SIZE",String(n)));
                    check(guest.records().find(r=>r.op===41).args.join()===[bits(n),0n,0n].join());
                }
                for (const invalid of ["65537","-1","value < 0 ? 10 : 65537","true ? 20 : 40"]) {
                    const result = await compiler.compile(simple.replace("SIZE",invalid),{sharedView:3});
                    check(result.diagnostic && !result.wasm);
                }
                const plain = await snapshot(source.slice(0,source.indexOf("VStack"))+
                    'Text("X").foregroundColor(value == 0 ? .white : .black)\n}\n}');
                check(plain.half(4)<6 && plain.records().find(r=>r.op===22).args.every(x=>x===bits(1)));
            }
            async function testRows() {
                const board = String.raw`import SwiftUI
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
                    }`;
                const view = await snapshot(board,512);
                const {half, cell, string, records, put} = view;
                check(half(4) === 2 && half(6) === 126 && half(8) === 1 && half(10) === 1280);
                check(half(21) === 0x0507 && cell(25) === 0n && string(33,5) === "tiles");
                check(half(38) === 0x0604 && half(40) === 0x2000 && string(42,4) === "Tile");
                check(half(46) === 0x0201 && string(50,2) === "id");
                check(half(half(6)-11) === 0x6c04 && string(half(6)-5,5) === "right");
                function setRows(v,keys) {
                    for (const p of [8192,8448]) v.put(p,keys.length);
                    for (const start of [9216,12800]) {
                        new Uint8Array(v.b.buffer,start,3584).fill(0);
                        keys.forEach((key,i) => {
                            v.put(start+64*i,key>>>0);
                            v.put(start+64*i+24,2+i);
                            v.put(start+64*i+32,+(key === 0));
                            v.put(start+64*i+40,i%5);
                        });
                    }
                }
                function refuse(v) {
                    const bytes = new Uint8Array(v.b.buffer);
                    const previous = bytes.slice();
                    let failed = false;
                    try { v.g.ftls_plan3(); } catch (e) { failed = e instanceof WebAssembly.RuntimeError; }
                    check(failed && bytes.every((x,i) => previous[i] === x));
                }
                const ids = new Map(), seen = new Set();
                function draw(keys) {
                    setRows(view,keys);
                    const frame = records();
                    check(half(16388) === 2 && frame.length === 3+13*keys.length+Number(keys.includes(0)));
                    let i = 2;
                    for (const [index,key] of keys.entries()) {
                        const row = frame.slice(i,i+(key === 0 ? 14 : 13));
                        check(row.map(r=>r.op).join() === (key === 0 ?
                            "3,6,7,8,9,18,5,19,20,6,7,8,9,4" : "3,6,7,8,9,18,19,20,6,7,8,9,4"));
                        check(row[3].args[0] === BigInt(key>>>0) && row.at(-3).args[0] === BigInt(index+2));
                        check(row[5].args[0] === BigInt(+(key === 0)));
                        const subtree = row.map(r => r.id);
                        if (ids.has(key)) check(ids.get(key).join() === subtree.join());
                        else {
                            for (const id of new Set(subtree)) {
                                check(id !== 0n && !seen.has(id));
                                seen.add(id);
                            }
                            ids.set(key,subtree);
                        }
                        i += row.length;
                    }
                }
                const full = Array.from({length:32},(_,i)=>i-16);
                draw([]);
                draw([-1,0,-2147483648]);
                draw([-2147483648,-1,0]);
                draw([0,17,-1]);
                draw(full);
                draw([]);
                // Keep the viewport calculation outside the scans. The two
                // bodies use independent row fields and shared scalar inputs.
                const positioned = board.slice(0,board.indexOf("var body:")) + `
                    private let gap: CGFloat = 8
                    var body: some View {
                        GeometryReader { geometry in
                            let size = (geometry.size.width - gap * 5) / 4
                            ZStack {
                                ForEach(tiles) { tile in face(tile, size: size) }
                                Rectangle().fill(Color.white).frame(width: size + gap, height: size + gap)
                                ForEach(tiles) { other in
                                    Rectangle().fill(Color.white).offset(x: CGFloat(other.value) + size, y: CGFloat(other.row))
                                }
                            }
                            .frame(width: size * 4, height: size * 4)
                        }
                    }
                    private func origin(_ index: Int, _ tileSize: CGFloat) -> CGFloat {
                        gap + CGFloat(index) * (tileSize + gap)
                    }
                    private func face(_ tile: Tile, size: CGFloat) -> some View {
                        let x = origin(tile.col, size)
                        let y = origin(tile.row, size)
                        return Rectangle().fill(Color.white).frame(width: size, height: size).offset(x: x, y: y)
                    }
                }`;
                const positions = await snapshot(positioned,512);
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                const paletteSource = board.slice(0,board.indexOf("struct Board")) + `
                    struct Palette: View {
                        @State private var tiles: [Tile] = []
                        var body: some View {
                            ZStack { ForEach(tiles) { tile in Face(value: tile.value) } }
                        }
                    }
                    struct Face: View {
                        let value: Int
                        var body: some View {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7).fill(shade)
                                Text("Number").foregroundColor(shade)
                            }
                            .background(shade)
                        }
                        private var shade: Color {
                            switch value {
                            case 2: return Color(red: 0.93, green: 0.89, blue: 0.82)
                            case -1: return Color.white
                            default: return Color.black.opacity(0.5)
                            }
                        }
                    }`;
                const palette = await snapshot(paletteSource,512);
                let paletteIDs;
                for (const values of [[],[2,-1,4],[4,2,-1],[],[2,2,2]]) {
                    setRows(palette,values.map((_,i)=>i-1));
                    for (const base of [9216,12800]) {
                        values.forEach((value,i)=>palette.put(base+64*i+24,value>>>0));
                    }
                    const colors = palette.records().filter(r=>[29,22,30].includes(r.op));
                    check(colors.length===values.length*3);
                    const ids = colors.map(r=>r.id).join();
                    if (ids && paletteIDs) check(ids===paletteIDs);
                    if (ids) paletteIDs = ids;
                    values.forEach((value,i)=>{
                        const rgba = value===2 ? [0.93,0.89,0.82,1] : value===-1 ? [1,1,1,1] : [0,0,0,0.5];
                        const row = colors.slice(i*3,i*3+3);
                        check(row.map(r=>r.op).join()==="29,22,30");
                        check(row.every(r=>r.args.join()===rgba.map(bits).join()));
                    });
                }
                const stable = new Map();
                for (const [width,keys] of [[288.5,[]],[288.5,[-1,0,2]],[358,[2,-1,0]],[270,full],[270,[]]]) {
                    setRows(positions,keys);
                    positions.b.setFloat64(8704,width,true);
                    positions.b.setFloat64(8712,500,true);
                    for (const start of [9216,12800]) keys.forEach((key,i) => {
                        positions.put(start+64*i+8,(i-1)>>>0);
                        positions.put(start+64*i+16,(i%4)>>>0);
                    });
                    const size = (width-40)/4;
                    const frame = positions.records();
                    const offsets = frame.filter(r=>r.op===38);
                    const sizes = frame.filter(r=>r.op===23);
                    check(sizes.length===keys.length+3 && offsets.length===2*keys.length);
                    check(sizes.at(-3).args[1]===bits(size+8) && sizes.at(-2).args[1]===bits(size*4));
                    for (const [i,key] of keys.entries()) {
                        const first = offsets[i], second = offsets[i+keys.length];
                        check(first.args.join()===[bits(8+(i%4)*(size+8)),bits(8+(i-1)*(size+8))].join());
                        check(second.args.join()===[bits(2+i+size),bits(i-1)].join());
                        check(first.id!==second.id && BigInt.asIntN(32,first.id)===BigInt(key));
                        const pair = [first.id,second.id].join();
                        if (stable.has(key)) check(stable.get(key)===pair);
                        stable.set(key,pair);
                    }
                }
                setRows(positions,[1,1]);
                refuse(positions);
                // The first use of inset occurs in the row. The identical
                // calculation after the loop must also run with zero rows.
                const outer = await snapshot(positioned
                    .replace("private let gap", "@State private var inset = 0\nprivate let gap")
                    .replace("width: size, height: size", "width: size + CGFloat(inset), height: size")
                    .replace("width: size + gap", "width: size + CGFloat(inset)"),512);
                for (const [w,inset,keys] of [[288.5,3,[]],[270,7,[9]],[358,2,[]]]) {
                    setRows(outer,keys);
                    for (const p of [8192,8448]) outer.put(p+8,inset);
                    outer.b.setFloat64(8704,w,true);
                    const frames = outer.records().filter(r=>r.op===23);
                    check(frames.length === keys.length+3);
                    for (const f of frames.slice(0,keys.length+1)) {
                        check(f.args[1] === bits((w-40)/4+inset));
                    }
                }
                const entry = positioned.replace("let x = origin", "var x = origin")
                    .replace("let y = origin", "var y = origin")
                    .replace("return Rectangle()", `
                        let oldX = x
                        var width = size
                        switch tile.entering {
                        case .left: x += size + gap; width = oldX
                        case .right: x -= size + gap
                        case .up: y += size + gap
                        case .down: y -= size + gap
                        case nil: break
                        }
                        return Rectangle()`)
                    .replace("frame(width: size, height: size)", "frame(width: width, height: size)");
                const moving = await snapshot(entry,512);
                const keys = [4,2,3,0,-1];
                setRows(moving,keys);
                moving.b.setFloat64(8704,288.5,true);
                moving.b.setFloat64(8712,400,true);
                let entryIDs;
                for (const tag of [0,1,2,3,4,0]) {
                    for (const start of [9216,12800]) keys.forEach((_,i) => {
                        moving.put(start+64*i+40,(tag+i)%5);
                        moving.put(start+64*i+16,1);
                    });
                    const frame = moving.records();
                    const offsets = frame.filter(r=>r.op===38);
                    const sizes = frame.filter(r=>r.op===23);
                    const ids = frame.map(r=>r.id).join();
                    if (entryIDs) check(ids===entryIDs);
                    entryIDs = ids;
                    for (let i=0; i<keys.length; ++i) {
                        const direction = (tag+i)%5;
                        const x = [78.125,78.125,78.125,148.25,8][direction];
                        const y = [8,78.125,-62.125,8,8][direction];
                        check(offsets[i].args.join()===[bits(x),bits(y)].join());
                        check(sizes[i].args[1]===bits(direction===3 ? 78.125 : 62.125));
                    }
                }
                moving.put(9216+40,5);
                refuse(moving);
                const previewSource = board.slice(0,board.indexOf("struct Board")) + `
                    struct TilePreview: View {
                        @State private var tiles: [Tile] = []
                        @State private var dragOffset = CGSize.zero
                        @State private var previewDirection: Direction? = nil
                        @State private var movingIDs: Set<Int> = []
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
                            if let direction = previewDirection {
                                if movingIDs.contains(tile.id) || tile.merging {
                                    x += dragOffset.width
                                    y += dragOffset.height
                                } else {
                                    let limit = tileSize * 0.35
                                    let progress = min(1, max(abs(dragOffset.width), abs(dragOffset.height)) / limit)
                                    let stretch = tileSize * 0.08 * progress
                                    let squeeze = tileSize * 0.04 * progress
                                    switch direction {
                                    case .left: x -= stretch; width += stretch; height -= squeeze; y += squeeze / 2
                                    case .right: width += stretch; height -= squeeze; y += squeeze / 2
                                    case .up: y -= stretch; height += stretch; width -= squeeze; x += squeeze / 2
                                    case .down: height += stretch; width -= squeeze; x += squeeze / 2
                                    }
                                }
                            }
                            return Rectangle().fill(Color.white)
                                .frame(width: width, height: height)
                                .offset(x: x, y: y)
                        }
                    }`;
                const preview = await snapshot(previewSource,512);
                const previewKeys = [-2147483648,-7,0,1,23,2147483647];
                setRows(preview,previewKeys);
                function configure(v,tag,dx) {
                    for (const [base,bank] of [[8192,9216],[8448,12800]]) {
                        v.b.setFloat64(base+8,dx,true);
                        v.put(base+16,tag);
                        v.put(base+24,3);
                        [-2147483648,0,23].forEach((key,i)=>v.put(bank+2304+8*i,key>>>0));
                        previewKeys.forEach((key,i)=>{
                            v.put(bank+64*i+32,+(key===1));
                            v.put(bank+64*i+40,0);
                        });
                    }
                }
                let stablePreview;
                for (const tag of [0,3,0,3]) {
                    configure(preview,tag,-14);
                    const frame = preview.records();
                    const offsets = frame.filter(r=>r.op===38);
                    const sizes = frame.filter(r=>r.op===23);
                    check(offsets.length===6 && sizes.length===8);
                    const ids = frame.map(r=>r.id).join();
                    if (stablePreview) check(stablePreview===ids);
                    stablePreview = ids;
                    for (const [i,key] of previewKeys.entries()) {
                        const blocked = tag && (key===-7 || key===2147483647);
                        const x = !tag ? 8 : blocked ? 8-3.2 : -6;
                        check(offsets[i].args.join()===[bits(x),bits(blocked ? 8.8 : 8)].join());
                        check(sizes[i].args[1]===bits(blocked ? 43.2 : 40));
                        check(sizes[i].args[3]===bits(blocked ? 38.4 : 40));
                    }
                }
                preview.put(11528,0x80000000);
                refuse(preview);
                configure(preview,0,0);
                preview.records();
                const signed = await snapshot(previewSource.replace("width: width, height: height",
                    "width: dragOffset.width, height: height"),512);
                setRows(signed,previewKeys);
                configure(signed,0,-1);
                let trapped = false;
                try { signed.records(); } catch (error) { trapped = error instanceof WebAssembly.RuntimeError; }
                check(trapped);
                configure(signed,0,2);
                check(signed.records().find(r=>r.op===23).args[1]===bits(2));
                for (const [offset,value] of [[8192,33],[8192,1n<<32n],[9216,1n<<32n],[9248,2],[9256,5]]) {
                    setRows(view,[1]);
                    put(offset,value);
                    refuse(view);
                }
                setRows(view,[-1,0,-1]);
                refuse(view);
                // Both limits allow 31 rows. 32 would require either
                // 1,027 records or more than 49,152 bytes.
                const simple = board.slice(0,board.indexOf("HStack")) + "BODY\n} } } }";
                for (const body of [Array(32).fill('Text("x")').join("\n"), 'Text("'+"x".repeat(1536)+'")']) {
                    const v = await snapshot(simple.replace("BODY",body),512);
                    setRows(v,full.slice(0,31));
                    v.records();
                    setRows(v,full);
                    refuse(v);
                }
            }
            async function testSizes() {
                const probe = String.raw`import SwiftUI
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
                    }`;
                function populate(v, width = -12.75, height = 6.125) {
                    for (const [base, heights] of [[8192,11264],[8448,14848]]) {
                        v.b.setFloat64(base+8,width,true);
                        v.b.setFloat64(heights+8,height,true);
                        v.put(base+16,1);
                    }
                }
                function refuse(v, fn) {
                    const bytes = new Uint8Array(v.b.buffer);
                    const before = bytes.slice();
                    let trapped = false;
                    try { fn(); } catch (error) { trapped = error instanceof WebAssembly.RuntimeError; }
                    check(trapped && bytes.every((value,i)=>value === before[i]));
                }
                const v = await snapshot(probe);
                check(v.half(4) === 3 && v.half(41) === 0x0a0a && v.cell(45) === 0n);
                check(v.string(53,10) === "dragOffset");
                for (const [width,height] of [[-12.75,6.125],[-65536,65536],[0,-0]]) {
                    populate(v,width,height);
                    const frame = v.records();
                    check(v.half(16388) === 3);
                    const offsets = frame.filter(r=>r.op===38);
                    check(offsets.length === 2);
                    const bits = x=>new BigUint64Array(new Float64Array([x]).buffer)[0];
                    for (const [i,[x,y]] of [[width,height],[height,-2.5]].entries()) {
                        const r = offsets[i];
                        check(!r.text && r.id === frame[frame.indexOf(r)-1].id);
                        check(r.args.length === 2 && r.args[0] === bits(x) && r.args[1] === bits(y));
                    }
                }
                check(v.g.ftls_action3_0() === 5 && v.cell(8448) === 1n && v.cell(8464) === 0n);
                check(v.cell(8200) === v.cell(8456) && v.cell(11272) === v.cell(14856));
                // A failure in the second mutation cannot leave the first
                // replacement behind, even in the guest's staging bank.
                const low = await snapshot(probe,2);
                populate(low);
                refuse(low,low.g.ftls_action3_0);
                const bad = await snapshot(probe);
                for (const [a,b] of [[8200,8456],[11272,14856]]) {
                    for (const bits of [0x7ff8000000000001n,0x7ff0000000000000n,0xfff0000000000000n,
                                        0x7ff0000000000001n,0x40f0000000000001n]) {
                        populate(bad);
                        bad.put(a,bits);
                        bad.put(b,bits);
                        refuse(bad,bad.g.ftls_plan3);
                        refuse(bad,bad.g.ftls_action3_0);
                    }
                    populate(bad);
                    bad.put(b,0);
                    refuse(bad,bad.g.ftls_action3_0);
                }
                populate(bad);
                for (const base of [11264,14848]) {
                    for (const index of [0,2,3,31]) {
                        bad.put(base+index*8,1n<<63n);
                        refuse(bad,bad.g.ftls_plan3);
                        refuse(bad,bad.g.ftls_action3_0);
                        bad.put(base+index*8,0);
                    }
                }
            }
            async function testViewport() {
                const probe = String.raw`import SwiftUI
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
                    }`;
                const v = await snapshot(probe);
                const {half,word,cell,put,records,g,b} = v;
                check(half(4) === 4 && half(6) === 77 && half(8) === 0x0201);
                check(word(45) === 1 && word(49) === 3 && word(53) === 2 && word(57) === 3);
                check(word(61) !== 0 && word(65) === 1);
                const bits = n=>new BigUint64Array(new Float64Array([n]).buffer)[0];
                let previous;
                function resize(width,height,taps) {
                    b.setFloat64(8704,width,true);
                    b.setFloat64(8712,height,true);
                    const state = new Uint8Array(b.buffer,0,16384).slice();
                    const frame = records();
                    check(half(16388) === 4 && state.every((x,i)=>b.getUint8(i)===x));
                    check(frame.map(r=>r.op).join() === "0,3,28,29,23,6,7,8,9,38,12,4,23,23");
                    const ids = frame.map(r=>r.id).join();
                    if (previous) check(previous === ids);
                    previous = ids;
                    check(frame[7].args[0] === BigInt(taps) && cell(8192) === BigInt(taps));
                    const w = bits(width), h = bits(height);
                    check(frame[9].id === frame[5].id && frame[9].args.join() === [w,h].join());
                    for (const [i,target,alignment] of [[4,2,0],[12,1,3],[13,1,5]]) {
                        check(frame[i].id === frame[target].id);
                        check(frame[i].args.join() === [1,w,1,h,alignment].join());
                    }
                }
                resize(0,0,0);
                check(g.ftls_action3_0() === 1 && cell(8448) === 1n);
                put(8192,1);
                for (const [w,h] of [[320.5,599.125],[0,300],[400,0],[65536,65536],[0,0]]) resize(w,h,1);
                for (const address of [8704,8712]) {
                    for (const invalid of [-0.5,65536.25,NaN,Infinity,-Infinity]) {
                        b.setFloat64(address,invalid,true);
                        const bytes = new Uint8Array(b.buffer);
                        const before = bytes.slice();
                        for (const fn of [g.ftls_plan3,g.ftls_action3_0]) {
                            let trapped = false;
                            try { fn(); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
                            check(trapped && bytes.every((x,i)=>x===before[i]));
                        }
                    }
                    b.setFloat64(address,0,true);
                }
            }
            async function testGestureDiagnostic() {
                const probe = String.raw`import SwiftUI
                    import Isomer
                    import Observation

                    struct TranslationProbe: View {
                        @State private var count = 0
                        @State private var offset = CGSize.zero
                        var body: some View {
                            VStack {
                                Text("\(count)").offset(x: offset.width, y: offset.height)
                                Button("Next") { count += 1 }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 6)
                                    .onChanged { sample in
                                        let dx = sample.translation.width
                                        let dy = sample.translation.height
                                        offset = CGSize(width: dx, height: dy)
                                    }
                                    .onEnded { finished in
                                        if abs(finished.translation.width) >= 20 {
                                            count += 1
                                        }
                                        offset = .zero
                                    }
                            )
                        }
                    }`;
                const prefix = probe.slice(0,probe.indexOf(".gesture("));
                const ended = prefix + ".gesture(DragGesture().onEnded { event in count += 1 })\n}\n}";
                const custom = prefix + ".custom { item in count += 1 }\n}\n}";
                const change = prefix + ".onChange(of: count) { next in count = next }\n}\n}";
                for (const [source,name] of [[probe,"onChanged"],[ended,"onEnded"],
                                             [custom,"custom"],[change,"onChange"]]) {
                    const result = await compiler.compile(source,{sharedView:3});
                    check(!result.wasm && result.diagnostic.includes("unsupported named callback '." + name + "'"));
                }
                for (const modifier of [".onTapGesture { count += 1 }", ".onAppear { count += 1 }",
                    ".gesture(DragGesture(minimumDistance: 6).onChanged { offset = $0.translation })"]) {
                    const result = await compiler.compile(prefix + modifier + "\n}\n}",{sharedView:3});
                    check(result.diagnostic && !result.wasm);
                }
            }
            async function testScalarLayoutHelpers() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const {records,g,b,put,half,cell} = await snapshot(source);
                check(half(4) === 4);
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                let ids;
                // The same helper is expanded twice with different Int arguments.
                for (const [w,h,index,tile,x,y] of [[0,0,-1,40,-40,152],[390,844,0,79.5,8,270.5],
                    [844,390,1,57.5,73.5,204.5],[320.5,599.125,2,62.125,148.25,218.375],
                    [65536,65536,-1,16344,-16344,49064]]) {
                    b.setFloat64(8704,w,true);
                    b.setFloat64(8712,h,true);
                    put(8192,index >>> 0);
                    put(8448,index >>> 0);
                    const frame = records();
                    const current = frame.map(r=>r.id).join();
                    if (ids) check(current === ids);
                    ids = current;
                    const size = frame.find(r=>r.op===23);
                    check(size.args[1] === bits(tile) && size.args[3] === bits(tile));
                    check(frame.find(r=>r.op===38).args.join() === [bits(x),bits(y)].join());
                    check(g.ftls_action3_0() === 1 && cell(8448) === BigInt(index + 1));
                }
            }
            async function testStackedReader(probe) {
                const source = probe.replace("struct LayoutProbe", "struct StackProbe")
                    .replace("var body: some View {", `private let cream = Color(red: 0.97, green: 0.95, blue: 0.90)
                    var body: some View {
                        ZStack {
                            cream`)
                    .replace("private func board", "}\nprivate func board");
                const v = await snapshot(source);
                check(v.half(4) === 4 && v.half(8) === 0x0201);
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                let ids;
                for (const [w,h,board,tile,taps] of [[0,0,200,40,0],[390,844,358,79.5,1],
                    [844,390,270,57.5,2],[320.5,599.125,288.5,62.125,3],[0,0,200,40,4]]) {
                    v.b.setFloat64(8704,w,true);
                    v.b.setFloat64(8712,h,true);
                    const state = new Uint8Array(v.b.buffer,0,16384).slice();
                    const f = v.records();
                    check(state.every((x,i)=>v.b.getUint8(i)===x));
                    check(f.map(r=>r.op).join() === "0,25,28,29,23,3,25,28,29,23,38,4,23,12,6,8,9,4,23,4");
                    check(f[1].id === f[19].id && f[2].id === f[3].id && f[2].id === f[4].id);
                    check(f[5].id === f[18].id && f[2].id !== f[5].id);
                    check(f[2].args.join() === "0,0" && f[3].args.join() === [0.97,0.95,0.90,1].map(bits).join());
                    for (const [i,width,height,alignment] of [[4,w,h,0],[9,tile,tile,0],[12,board,board,0],[18,w,h,5]]) {
                        check(f[i].args.join() === [1,bits(width),1,bits(height),alignment].join());
                    }
                    const current = f.map(r=>r.id).join();
                    if (ids) check(ids === current);
                    ids = current;
                    check(f[15].args[0] === BigInt(taps) && v.g.ftls_action3_0() === 1);
                    check(v.cell(8448) === BigInt(taps + 1));
                    v.put(8192,taps + 1);
                }
                const extended = await snapshot(source.replace("cream\n","cream.ignoresSafeArea()\n"));
                for (const [w,h] of [[0,0],[390,844],[844,390],[320.5,599.125]]) {
                    extended.b.setFloat64(8704,w,true);
                    extended.b.setFloat64(8712,h,true);
                    const f=extended.records();
                    check(extended.half(4)===6 && extended.half(16388)===6);
                    check(f.map(r=>r.id).filter((_,i)=>i!==5).join()===ids);
                    check(f.slice(2,6).map(r=>r.op).join()==="28,29,23,48");
                    check(f[5].id===f[2].id && f[5].args.length===0 && f[5].text==="");
                    for (const [i,alignment] of [[4,0],[19,5]]) {
                        check(f[i].args.join()===[1,bits(w),1,bits(h),alignment].join());
                    }
                }
                for (const invalid of ["cream.padding()", "cream.ignoresSafeArea(edges: .top)", "cream; Color.black"]) {
                    const result = await compiler.compile(source.replace("cream\n", invalid+"\n"),{sharedView:3});
                    check(result.diagnostic && !result.wasm);
                }
                const shadow = source.replaceAll("geometry","Color").replace("VStack {","VStack {\nColor.white");
                check((await compiler.compile(shadow,{sharedView:3})).diagnostic);
                check(v.records()[15].args[0] === 5n);
            }
            async function testComputedLayout() {
                const probe = String.raw`import SwiftUI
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
                    }`;
                await testStackedReader(probe);
                const {records,g,b,put,half} = await snapshot(probe);
                check(half(4) === 4);
                const bits = n => new BigUint64Array(new Float64Array([n]).buffer)[0];
                let ids;
                // Reference values from stock Swift, including both clamp directions.
                for (const [w,h,board,tile,x,y] of [[0,0,200,40,48,-21.25],
                    [390,844,358,79.5,87.5,-41],[844,390,270,57.5,65.5,-30],
                    [320.5,599.125,288.5,62.125,70.125,-32.3125],
                    [65536,65536,65416,16344,16352,-8173.25]]) {
                    b.setFloat64(8704,w,true);
                    b.setFloat64(8712,h,true);
                    const frame = records();
                    const current = frame.map(r=>r.id).join();
                    if (ids) check(current === ids);
                    ids = current;
                    const sizes = frame.filter(r=>r.op===23);
                    check(sizes.length===3);
                    for (const [i,width,height] of [[0,tile,tile],[1,board,board],[2,w,h]]) {
                        check(sizes[i].args[1] === bits(width) && sizes[i].args[3] === bits(height));
                    }
                    check(frame.find(r=>r.op===38).args.join() === [bits(x),bits(y)].join());
                    check(g.ftls_action3_0() === 1);
                    put(8192,b.getUint32(8448,true));
                }
                const converted = await snapshot(probe.replace("gap + tileSize","CGFloat(taps) * gap"));
                for (const taps of [-3,0,2]) {
                    converted.put(8192,taps >>> 0);
                    converted.put(8448,taps >>> 0);
                    check(converted.records().find(r=>r.op===38).args[0] === bits(taps * 8));
                }
                // Only the selected arm may reject a computed dimension.
                const branch = await snapshot(probe.replace("@State private var taps",
                    "@State private var show = false\n@State private var taps")
                    .replace('Text("\\(taps)")',
                        'if show { Text("Invalid").frame(width: tileSize - boardSize) }'));
                branch.records();
                branch.put(8192,1);
                branch.put(8448,1);
                for (const [from,to] of [["width: tileSize","width: -tileSize"],
                    ["width: tileSize","width: boardSize * 1000"],
                    ["height: tileSize","height: tileSize / (gap - gap)"],
                    ["x: gap + tileSize","x: (gap - gap) / (gap - gap)"],
                    ["y: shift - abs(tileSize / 2)","y: -boardSize * 1000"], [null,null]]) {
                    const v = from ? await snapshot(probe.replace(from,to)) : branch;
                    const state = new Uint8Array(v.b.buffer,0,16384).slice();
                    let trapped = false;
                    try { v.g.ftls_plan3(); } catch(e) { trapped = e instanceof WebAssembly.RuntimeError; }
                    check(trapped && state.every((x,i)=>v.b.getUint8(i)===x));
                }
            }
            async function testReplacements() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const {g,b,half,word,cell,records} = await snapshot(source,512);
                check(half(4) === 5 && half(8) === 2 && b.getUint8(10) === 3);
                // An empty row loop still declares the font capability.
                const styled = await snapshot(source.replace('Text("Leader")','Text("Leader").fontWeight(.bold)'),512);
                check(styled.half(4)===6);
                styled.records();
                check(styled.half(16388)===6);
                for (let p=half(6)-48;p<half(6);p+=16) check(word(p+4) === 3);
                const sites = new Map();
                function apply(action,round,rows) {
                    const bytes = new Uint8Array(b.buffer);
                    const before = bytes.slice();
                    check(g["ftls_action3_"+action]() === 3);
                    check(bytes.every((x,i)=>x === before[i] || (8448<=i && i<8464) || (12800<=i && i<14848)));
                    check(cell(8448) === BigInt(round) && cell(8456) === BigInt(rows.length));
                    for (let i=0;i<32;i++) for (let j=0;j<8;j++) {
                        check(cell(12800+64*i+8*j) === BigInt(rows[i]?.[j] ?? 0));
                    }
                    bytes.copyWithin(8192,8448,8704);
                    bytes.copyWithin(9216,12800,14848);
                    const frame = records();
                    check(half(16388) === 5);
                    const values = frame.filter(r=>r.op===8).map(r=>Number(r.args[0]));
                    check(values.join() === [round,...rows.flatMap(([id,points])=>[id,points])].join());
                    const stacks = frame.filter(r=>r.op===3 && r.args[0]===1n);
                    check(stacks.length === rows.length && new Set(stacks.map(r=>r.id)).size === rows.length);
                    for (const [i,[key]] of rows.entries()) {
                        if (sites.has(key)) check(sites.get(key) === stacks[i].id);
                        sites.set(key,stacks[i].id);
                    }
                }
                const original = records().map(r=>r.id).join();
                apply(0,1,[[7,21,1],[3,15],[9,12]]);
                apply(1,2,[[9,34,1],[7,31]]);
                // An overflow after the array literal or a fuel failure on
                // the second update must leave even the scratch rows alone.
                function refuse(v,index) {
                    const bytes = new Uint8Array(v.b.buffer);
                    const before = bytes.slice();
                    let trapped = false;
                    try { v.g["ftls_action3_"+index](); } catch(e) { trapped = e instanceof WebAssembly.RuntimeError; }
                    check(trapped && bytes.every((x,i)=>x===before[i]));
                }
                // 3.5 keeps even the private candidate bank intact if
                // the second statement of a called method fails.
                const resetMethod = source.replace("results = []; round = 0", "restart()")
                    .replace(/}\s*$/, `
                        private func restart() { results = []; round += 1 }
                    }`);
                const shortCall = await snapshot(resetMethod,2);
                shortCall.put(8200,1); shortCall.put(8456,1);
                shortCall.put(9216,7); shortCall.put(12800,7);
                refuse(shortCall,2);
                const lateTrap = await snapshot(resetMethod,512);
                lateTrap.put(8192,2147483647); lateTrap.put(8448,2147483647);
                lateTrap.put(8200,1); lateTrap.put(8456,1);
                lateTrap.put(9216,7); lateTrap.put(12800,7);
                refuse(lateTrap,2);
                lateTrap.put(8192,8); lateTrap.put(8448,8);
                check(lateTrap.g.ftls_action3_2()===3);
                check(lateTrap.cell(8448)===9n && lateTrap.cell(8456)===0n);
                check(lateTrap.cell(8200)===1n && lateTrap.cell(9216)===7n);
                const overflow = await snapshot(source.replace("round = 1","round += 1"));
                overflow.put(8192,2147483647);
                overflow.put(8448,2147483647);
                refuse(overflow,0);
                const low = await snapshot(source,2);
                refuse(low,0);
                refuse(low,1);
                apply(2,0,[]);
                check(records().map(r=>r.id).join() === original);
                apply(2,0,[]); // An identical replacement still selects both slots.

                // Single-row writes keep the vector's existing mask bit.
                // All rejection paths must leave the entire page intact.
                const actions = source.replace("results = []; round = 0", `
                    results.append(ResultRow(id: round, points: -1, leader: true))
                    round += 1
                }
                Button("Edit") {
                    results[round] = ResultRow(id: 7, points: round)`);
                const edit = await snapshot(actions,512);
                check(edit.half(4) === 6);
                const page = new Uint8Array(edit.b.buffer);
                function commit() {
                    page.copyWithin(8192,8448,8704);
                    page.copyWithin(9216,12800,14848);
                    return edit.records().filter(r=>r.op===3 && r.args[0]===1n).map(r=>r.id);
                }
                function setRound(n) {
                    edit.put(8192,n);
                    edit.put(8448,n);
                }
                refuse(edit,3); // Empty collection.
                check(edit.g.ftls_action3_0() === 3);
                const ids = commit();
                refuse(edit,3); // Index 1 would duplicate ID 7 at index 0.
                setRound(3);
                refuse(edit,3); // End index.
                refuse(edit,2); // Duplicate append.
                setRound(0xffffffff);
                refuse(edit,3);
                setRound(0x7fffffff);
                refuse(edit,2); // Later scalar overflow.
                setRound(0);
                check(edit.g.ftls_action3_3() === 2 && edit.cell(8456)===3n);
                check(edit.cell(12800)===7n && edit.cell(12808)===0n && edit.cell(12816)===0n);
                check(commit().join()===ids.join());
                for (let n=3;n<32;n++) {
                    setRound(100+n);
                    check(edit.g.ftls_action3_2() === 3 && edit.cell(8456)===BigInt(n+1));
                    check(edit.cell(8448)===BigInt(101+n));
                    const p=12800+64*n;
                    check(edit.cell(p)===BigInt(100+n) && edit.cell(p+8)===0xffffffffn && edit.cell(p+16)===1n);
                    check(page.subarray(p+24,14848).every(x=>x===0));
                    check(commit().slice(0,3).join()===ids.join());
                }
                refuse(edit,2); // Full vector, fresh key.
                const tight = await snapshot(actions,5);
                tight.put(8200,3);
                for (let i=0;i<3;i++) tight.put(9216+64*i,i+1);
                refuse(tight,2);

                // Earlier scalar writes feed a later edit through private
                // locals. Read both operands twice, including the index.
                const sequential = source
                    .replace("var round = 0", "var round = 0\n@State private var ready = false")
                    .replace("results = []; round = 0", `
                        round += 1
                        ready = !ready
                        results.append(ResultRow(id: round, points: round, leader: ready))
                    }
                    Button("Change") {
                        round -= 1
                        results[round] = ResultRow(id: round, points: round)`);
                // Entry and both scalar assignments fit. The append
                // exhausts fuel after their computed values are ready.
                const failedEdit = await snapshot(sequential,3);
                failedEdit.put(8192,8); failedEdit.put(8448,8);
                refuse(failedEdit,2);
                const seq = await snapshot(sequential,512);
                check(seq.half(4)===6);
                const bank = new Uint8Array(seq.b.buffer);
                function publish() {
                    bank.copyWithin(8192,8448,8704);
                    bank.copyWithin(9216,12800,14848);
                }
                refuse(seq,3); // Computed index -1.
                seq.put(8192,1n<<32n);
                refuse(seq,2); // A dirty high half cannot be silently truncated.
                seq.put(8192,0x7fffffff);
                refuse(seq,2);
                seq.put(8192,0);
                seq.put(8200,2);
                refuse(seq,2); // Malformed input Bool.
                seq.put(8200,0);
                check(seq.g.ftls_action3_2()===7);
                check(seq.cell(8448)===1n && seq.cell(8456)===1n && seq.cell(8464)===1n);
                check(seq.cell(12800)===1n && seq.cell(12808)===1n && seq.cell(12816)===1n);
                publish();
                seq.put(8192,0);
                refuse(seq,2); // The computed ID collides after both scalar writes.
                seq.put(8192,1);
                check(seq.g.ftls_action3_3()===5);
                check(seq.cell(8448)===0n && seq.cell(8464)===1n && seq.cell(12800)===0n);
                check(seq.cell(12808)===0n && seq.cell(12816)===0n);
                publish();
                check(seq.g.ftls_action3_2()===7);
                check(seq.cell(12864)===1n && seq.cell(12872)===1n && seq.cell(12880)===0n);

                // Later writes cannot change a field already captured
                // for append, even when the same scalar is updated again.
                const insertion = "results.append(ResultRow(id: round, points: round, leader: ready))";
                const repeated = await snapshot(sequential.replace(insertion,
                    insertion + "; ready = !ready; round += 1"),512);
                repeated.put(8192,0x7ffffffe);
                refuse(repeated,2); // The final increment traps after the row has been checked.
                repeated.put(8192,3);
                check(repeated.g.ftls_action3_2()===7);
                check(repeated.cell(8448)===5n && repeated.cell(8456)===0n && repeated.cell(8464)===1n);
                check(repeated.cell(12800)===4n && repeated.cell(12808)===4n && repeated.cell(12816)===1n);
                check(repeated.cell(8192)===3n && repeated.cell(8200)===0n && repeated.cell(8208)===0n);

                // Each call sees the preceding count and scalar values.
                // Inspect the candidate without committing it to the host.
                const batchSource = source.replace("results = []; round = 0", `
                    results = []; round = 0; add(); add()
                }
                Button("Replace") {
                    add()
                    results[0] = ResultRow(id: 9, points: round)
                    results.append(ResultRow(id: 0, points: 23))
                }
                Button("Duplicate") {
                    add()
                    results.append(ResultRow(id: 0, points: 23))
                    results = []
                }
                Button("Bounds") {
                    add()
                    results[1] = ResultRow(id: 5, points: 4)
                }
                Button("Grow") {
                    add(); add()`).replace(/}\s*$/, `
                    private func add() {
                        results.append(ResultRow(id: round, points: round))
                        round += 1
                    }
                }`);
                const batch = await snapshot(batchSource,512);
                check(batch.g.ftls_action3_2()===3);
                check(batch.cell(8448)===2n && batch.cell(8456)===2n);
                check(batch.cell(12800)===0n && batch.cell(12808)===0n);
                check(batch.cell(12864)===1n && batch.cell(12872)===1n);
                check(batch.g.ftls_action3_3()===3);
                check(batch.cell(8448)===1n && batch.cell(8456)===2n);
                check(batch.cell(12800)===9n && batch.cell(12808)===1n);
                check(batch.cell(12864)===0n && batch.cell(12872)===23n);
                refuse(batch,4); // A later clear cannot hide a duplicate.
                refuse(batch,5); // The new count is one.
                batch.put(8200,31);
                for (let i=0;i<31;i++) batch.put(9216+64*i,i+2);
                refuse(batch,6); // Only the second append exceeds capacity.
                batch.put(8200,32);
                batch.put(9216+64*31,0);
                check(batch.g.ftls_action3_2()===3); // Clear frees key 0.
                check(batch.cell(8200)===32n && batch.cell(8456)===2n);
                check(batch.cell(12800)===0n && batch.cell(12864)===1n);
                check(new Uint8Array(batch.b.buffer,12928,1920).every(x=>x===0));
                refuse(await snapshot(batchSource,5),2);

                // A guest may return a mask missing the array bit even
                // when it changed only the rows and left the count equal.
                // Standings ends its three actions with i32.const 3, end.
                const {wasm} = await compiler.compile(source,{sharedView:3,fuel:512});
                const malformed = new Uint8Array(wasm);
                const ends = [];
                malformed.forEach((op,i)=>{
                    if (op===0x41 && malformed[i+1]===3 && malformed[i+2]===0x0b) ends.push(i+1);
                });
                check(ends.length === 3);
                malformed[ends[0]] = 1;
                const draft = new WebAssembly.Instance(await WebAssembly.compile(malformed)).exports;
                const bytes = new Uint8Array(draft.memory.buffer);
                const data = new DataView(draft.memory.buffer);
                for (const p of [8200,8456]) data.setUint32(p,3,true);
                for (const p of [9216,12800]) {
                    for (let i=0;i<3;i++) data.setUint32(p+64*i,i,true);
                }
                const prior = bytes.slice();
                const mask = draft.ftls_action3_0();
                check(mask === 1 && data.getUint32(8456,true) === 3);
                const mayPublish = (mask & 2) !== 0 ||
                    bytes.subarray(12800,14848).every((x,i)=>x===prior[12800+i]);
                check(!mayPublish && bytes.subarray(9216,11264).every((x,i)=>x===prior[9216+i]));

                // Fill all 32 rows before shrinking to one.
                const full = Array.from({length:32},(_,i)=>'ResultRow(id: '+i+', points: '+i+')');
                const one = source.replace(/ResultRow\(id: 9, points: 34, leader: true\),\s*/, "");
                const large = await snapshot(one.replace("results = []","results = ["+full.join(",")+"]"),512);
                check(large.g.ftls_action3_2() === 3 && large.cell(8456) === 32n);
                check(large.cell(12800+31*64) === 31n);
                const memory = new Uint8Array(large.b.buffer);
                memory.copyWithin(8192,8448,8704);
                memory.copyWithin(9216,12800,14848);
                large.records();
                check(large.g.ftls_action3_1() === 3 && large.cell(8456) === 1n);
                check(memory.subarray(12800+64,14848).every(x=>x===0));
            }
            async function testComposition() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const view = await snapshot(source,512);
                function render(v,width,count,active) {
                    const {b,records,put,half} = v;
                    check(half(4) === 4);
                    for (const base of [8192,8448]) {
                        put(base,count);
                        put(base+8,active);
                    }
                    b.setFloat64(8704,width,true);
                    b.setFloat64(8712,480,true);
                    const frame = records();
                    const find = code=>frame.filter(r=>r.op===code);
                    check(find(5).filter(r=>r.args[0]===1n).map(r=>r.text).join() === "Score,Best,Live");
                    check(find(5).filter(r=>r.text==="Active").length===2*active);
                    check(find(8).map(r=>r.args[0]).join() === [count,9,count].join());
                    check(find(18).map(r=>r.args[0]).join() === [active,0,active].join());
                    function double(bits) {
                        const d=new DataView(new ArrayBuffer(8));
                        d.setBigUint64(0,bits,true);
                        return d.getFloat64(0,true);
                    }
                    check(find(23).map(r=>double(r.args[1])).join() === [60,60,width,width].join());
                    const ids=frame.filter(r=>[3,6,12,18].includes(r.op)).map(r=>r.id);
                    check(new Set(ids).size === ids.length);
                    return ids.join();
                }
                const ids=render(view,0,3,1);
                check(render(view,320.5,3,1)===ids);
                check(view.g.ftls_action3_0()===3 && view.cell(8448)===4n && view.cell(8456)===0n);
                check(render(view,640,4,0)===ids);
                const edited=await snapshot(source.replace('Text("Active")','Text("Active").font(.body)'),512);
                check(render(edited,320.5,4,0)===ids);
                const rows = String.raw`import SwiftUI
                    import Isomer
                    import Observation

                    struct Result: Identifiable {
                        let id: Int
                        var points: Int
                        var leader = false
                    }

                    struct RowScreen: View {
                        @State private var results: [Result] = []
                        @State private var total = 1
                        var body: some View {
                            VStack {
                                ForEach(results) { result in
                                    line(result, label: "Points")
                                }
                                Button("Play") {
                                    results = [Result(id: -7, points: 20, leader: true), Result(id: 2, points: -9)]
                                }
                            }
                        }

                        private func line(_ item: Result, label title: String, show: Bool = true) -> some View {
                            HStack {
                                Cell(title: title, value: item.points, key: item.leader)
                                if show { Text("Total \(total)") }
                            }
                        }
                    }

                    struct Cell: View {
                        let title: String
                        let value: Int
                        let key: Bool
                        var body: some View {
                            VStack {
                                Text(title)
                                Text("\(value)")
                                if key { Text("Leader") }
                            }
                        }
                    }`;
                const r = await snapshot(rows,512);
                check(r.half(4)===5);
                for (const base of [8200,8456]) r.put(base,1);
                check(r.g.ftls_action3_0()===1);
                const bytes=new Uint8Array(r.b.buffer);
                bytes.copyWithin(8192,8448,8704);
                bytes.copyWithin(9216,12800,14848);
                function rowIDs(values) {
                    const frame=r.records();
                    const ints=frame.filter(x=>x.op===8);
                    check(ints.map(x=>BigInt.asIntN(32,x.args[0])).join()===values);
                    check(frame.filter(x=>x.text==="Leader").length===1);
                    const ids=ints.map(x=>x.id);
                    check(new Set(ids).size===4);
                    return ids;
                }
                const before=rowIDs("20,1,-9,1");
                for (const base of [9216,12800]) {
                    const first=bytes.slice(base,base+64);
                    bytes.copyWithin(base,base+64,base+128);
                    bytes.set(first,base+64);
                }
                check(rowIDs("-9,1,20,1").join() === before.slice(2).concat(before.slice(0,2)).join());
            }
            async function testBoundedState() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const {g,b,cell,word,half,put,records,string} = await snapshot(source,512);
                const bytes = new Uint8Array(b.buffer);
                check(half(4) === 6 && half(6) === 188);
                check(half(28) === 0x409 && cell(32) === 0n && string(40,4) === "step");
                check(word(44) === 0x407 && string(48,7) === "Heading");
                check(string(55,19) === "\x02up\x04down\x04left\x05right");
                check(half(74) === 0x408 && half(90) === 0x60a);
                // Independently validate the candidate before applying its mask.
                function members() {
                    const n = Number(cell(8456));
                    if (n > 32) return null;
                    const keys = [];
                    for (let i=0; i<32; i++) {
                        const x = cell(15104+8*i);
                        if (i >= n) {
                            if (x !== 0n) return null;
                        } else {
                            const k = Number(BigInt.asIntN(32,x));
                            if (x > 0xffffffffn || (i && keys[i-1] >= k)) return null;
                            keys.push(k);
                        }
                    }
                    return keys;
                }
                function tap(i,mask,want) {
                    const prior = bytes.slice(8192,8448);
                    const bank = bytes.slice(9216,12800);
                    check(g["ftls_action3_"+i]() === mask && word(128+i*16) === mask);
                    check(prior.every((v,j)=>bytes[8192+j]===v) && bank.every((v,j)=>bytes[9216+j]===v));
                    check(members()?.join() === want);
                    bytes.copyWithin(8192,8448,8704);
                    bytes.copyWithin(11264,14848,15360);
                }
                function render(flags,x,y) {
                    const frame = records();
                    check(frame.filter(r=>r.op===18).map(r=>r.args[0]).join("") === flags);
                    check(b.getFloat64(8208,true) === x && b.getFloat64(11280,true) === y);
                    const offset = frame.find(r=>r.op===38);
                    check(offset.args[0] === cell(8208) && offset.args[1] === cell(11280));
                }
                render("0001",0,0);
                tap(0,15,"-9,0,5");
                render("1100",-2.75,4.5);
                tap(1,2,"-9,-7,0,5");
                render("1110",-2.75,4.5);
                tap(1,2,"-9,-7,0,5");
                const old = bytes.slice();
                for (const value of [-9,-10]) {
                    put(15112,BigInt.asUintN(32,BigInt(value)));
                    check(members() === null); // duplicate or unordered, no publication
                    bytes.set(old);
                }
                function refuse(call,mem=bytes) {
                    const prior = mem.slice();
                    let trapped = false;
                    try { call(); } catch(e) { trapped = e instanceof WebAssembly.RuntimeError; }
                    check(trapped && prior.every((x,i)=>x===mem[i]));
                }
                for (const [address,value] of [[8192,5],[8448,1],[8200,33],[11520,1n<<32n],[11768,1]]) {
                    put(address,value);
                    if (address < 8448) put(address+256,value);
                    if (address >= 11520) put(address+3584,value);
                    refuse(g.ftls_plan3);
                    refuse(g.ftls_action3_2);
                    bytes.set(old);
                }
                put(8200,32); put(8456,32);
                for (let i=0; i<32; ++i) {
                    const k = BigInt.asUintN(32,BigInt(i-16));
                    put(11520+i*8,k); put(15104+i*8,k);
                }
                tap(1,2,Array.from({length:32},(_,i)=>i-16).join());
                refuse(g.ftls_action3_3); // no 33rd member or partial size reset
                render("1110",-2.75,4.5);
                tap(2,7,"");
                render("0001",0,0);
                tap(3,14,"42");
                tap(1,2,"-7,42");
                render("0011",0,0);
                const late = await snapshot(source,4);
                refuse(late.g.ftls_action3_0,new Uint8Array(late.b.buffer));
            }
            async function testOptionalBool() {
                const source = String.raw`import SwiftUI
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
                    }`;
                const {g,b,word,half,cell,put,records} = await snapshot(source);
                check(half(4) === 6 && half(25) === 0x0405 && cell(29) === 0n);
                check(word(62) === 3 && word(78) === 3 && word(94) === 1);
                const conditions = ["1,0,0,1","0,1,0,0","0,1,1,1"];
                const bytes = new Uint8Array(b.buffer);
                function render(tag,count) {
                    const frame = records();
                    check(half(16388) === 6 && cell(8192) === BigInt(tag));
                    check(frame.filter(r=>r.op===18).map(r=>r.args[0]).join() === conditions[tag]);
                    check(frame.find(r=>r.op===8).args[0] === BigInt(count));
                    return frame.filter(r=>r.op===12).map(r=>r.id).join();
                }
                const buttons = render(0,0);
                for (const [action,mask,tag,count] of [[0,3,2,1],[1,3,1,2],[2,1,0,2],[2,1,0,2]]) {
                    const before = bytes.slice(8192,8448);
                    check(g["ftls_action3_"+action]() === mask);
                    check(before.every((x,i)=>x===bytes[8192+i]));
                    check(cell(8448) === BigInt(tag) && cell(8456) === BigInt(count));
                    bytes.copyWithin(8192,8448,8704);
                    check(render(tag,count) === buttons);
                }
                for (const [current,candidate] of [[3,3],[1n<<32n,1n<<32n],[1,2],[0,3]]) {
                    put(8192,current);
                    put(8448,candidate);
                    for (const fn of [g.ftls_plan3,g.ftls_action3_0]) {
                        const prior = bytes.slice();
                        let trapped = false;
                        try { fn(); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
                        check(trapped && prior.every((x,i)=>x===bytes[i]));
                    }
                }
                const late = await snapshot(source,2);
                for (const fn of [late.g.ftls_action3_0,late.g.ftls_action3_1]) {
                    let trapped = false;
                    try { fn(); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
                    check(trapped && late.cell(8448)===0n && late.cell(8456)===0n);
                }
            }
            try {
                await testBranches();
                await testOptionalBool();
                await testBoundedState();
                await testComposition();
                await testReplacements();
                await testViewport();
                await testGestureDiagnostic();
                await testScalarLayoutHelpers();
                await testComputedLayout();
                await testSizes();
                await testShapes();
                await testRows();
                await testTextStyles();
                await testLiteralRanges();
                await testPartitions();
                await testClipAndShadow();
                await testTileEffects();
                await testRowSearches();
                await testMultilineAlignment();
                const {render,g,put,cell} = await compile(source);
                const before = render();
                check(g.ftls_action3_0() === 3 && cell(8448) === 1n && cell(8456) === 1n);
                check(cell(8192) === 0n && cell(8200) === 0n);
                put(8192,1); put(8200,1);
                const after = render();
                check(before[0] === after[0] && before[1] !== after[1]);
                check(g.ftls_action3_0() === 3 && cell(8448) === 2n && cell(8456) === 0n);
                const edited = await compile(source.replace("Next","Advance"));
                check(edited.render()[0] === before[0]);
                const methods = source.replace("count += 1; ready = !ready", "advance()")
                    .replace(/}\s*$/, `
    private func advance() { bump(); ready = !ready }
    private func bump() { count += 1 }
}`);
                // A 3.0 host dispatches on a private copy. The first
                // assignment may reach scratch before the next one traps.
                const privateCall = await compile(methods,2);
                let failedCall = false;
                try { privateCall.g.ftls_action3_0(); }
                catch (e) { failedCall = e instanceof WebAssembly.RuntimeError; }
                check(failedCall && privateCall.cell(8192)===0n && privateCall.cell(8200)===0n);
                check(privateCall.cell(8448)===1n && privateCall.cell(8456)===0n);
                // Discard that copy and retry on a fresh instance.
                const delegated = await compile(methods);
                check(delegated.render()[0] === before[0]);
                check(delegated.g.ftls_action3_0() === 3);
                check(delegated.cell(8448) === 1n && delegated.cell(8456) === 1n);
                const cycle = await compiler.compile(methods.replace("bump();", "advance();"), {sharedView:3});
                check(cycle.diagnostic && delegated.render()[0] === before[0]);
                const steps = methods.replace("advance() }", "count = 0; advance(); advance() }");
                const advanced = await compile(steps);
                advanced.put(8192,100);
                check(advanced.g.ftls_action3_0()===3);
                check(advanced.cell(8192)===100n && advanced.cell(8448)===2n && advanced.cell(8456)===0n);
                const overwritten = await snapshot(source.replace("count += 1;", "count += 1; count = 0;"));
                overwritten.put(8192,0x7fffffff);
                overwritten.put(8448,0x7fffffff);
                const originalPage = new Uint8Array(overwritten.b.buffer).slice();
                let overflowed = false;
                try { overwritten.g.ftls_action3_0(); } catch (e) { overflowed = e instanceof WebAssembly.RuntimeError; }
                check(overflowed && new Uint8Array(overwritten.b.buffer).every((x,i)=>x===originalPage[i]));
                const starved = await snapshot(steps,5);
                const untouched = new Uint8Array(starved.b.buffer).slice();
                let exhausted = false;
                try { starved.g.ftls_action3_0(); } catch (e) { exhausted = e instanceof WebAssembly.RuntimeError; }
                check(exhausted && new Uint8Array(starved.b.buffer).every((x,i)=>x===untouched[i]));
                const low = await compile(source,2);
                let trapped = false;
                try { low.g.ftls_action3_0(); } catch (e) { trapped = e instanceof WebAssembly.RuntimeError; }
                check(trapped && low.cell(8192) === 0n && low.cell(8200) === 0n);
                low.render();
                const invalid = await compiler.compile(source.replace("if ready","if count"),{sharedView:3});
                check(invalid.diagnostic && render()[0] === before[0]);
            } finally { compiler.close(); }
        });
        console.log("FTV3 conditional snapshots, stable IDs, staged writes and fuel recovery passed.");
        console.log("513 samples matched Swift. Edits, signature checks, traps and recovery passed.");
    } finally {
        server.close();
        await browser.close();
    }
}
check().catch(error => { console.error(error); process.exitCode = 1; });
