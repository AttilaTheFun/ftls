const {chromium} = require("playwright-core");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");

async function check() {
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
        console.log("513 samples matched Swift. Edits, signature checks, traps and recovery passed.");
    } finally {
        server.close();
        await browser.close();
    }
}
check().catch(error => { console.error(error); process.exitCode = 1; });
