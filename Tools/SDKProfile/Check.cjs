// Test-only isolated host. Both engines run exactly these bytes.
async function exercise(files) {
    const instantiate = async name => {
        const mod = await WebAssembly.compile(files[name])
        if (WebAssembly.Module.imports(mod).length) throw Error("unexpected host import in " + name)
        return (await WebAssembly.instantiate(mod, {})).exports
    }
    const json = n => JSON.parse(new TextDecoder().decode(files[n]))
    const p = json("profile.json")
    const bits = v => new Int32Array(new Float32Array([v]).buffer)[0]
    const values = [bits(0), bits(-0), bits(1), bits(-1), bits(2.5), bits(-0.125), bits(Math.PI / 2),
                    bits(Infinity), bits(-Infinity), 0x7fc00000, 0xffc12345 | 0, 0x7f800001, 1, 0x7f7fffff]
    const rows = [[0,0,1,Math.PI/2,1,0,0], [0,0,0,2,1,2,3], [2,-3,4,5,4,5,6]].map(v => v.map(bits))
    for (let slot = 0; slot < 7; ++slot) {
        for (const v of values) {
            const row = [2,-1,3,0.75,-2,0.5,4].map(bits)
            row[slot] = v
            rows.push(row)
        }
    }
    for (let i = -32; i <= 32; i++) rows.push([i,1,-i/5,i*0.17,4-i,i/8,-3].map(bits))
    const result = {}
    for (const name of ["Initial", "Edited", "Raw"]) {
        const oracle = await instantiate(name + ".stock.wasm")
        oracle._initialize()
        if (!oracle.seal()) throw Error("stock seal")
        const b = await instantiate("build.wasm")
        b._initialize()
        const memory = b[p.memory]
        if (!b.seal() || b[p.table].length !== p.tableStart || memory.buffer.byteLength !== p.pages * 65536) {
            throw Error("layout")
        }
        if (p.maximumPages > 512) throw Error("memory policy")
        try {
            memory.grow(p.maximumPages)
            throw Error("unbounded memory")
        } catch (error) {
            if (!(error instanceof RangeError)) throw error
        }
        const reserve = 2 * p.dataBytes, start = b.malloc(reserve)
        const plan = json(name + ".bindings")
        if (!start || start > p.dataStart || start + reserve < p.dataStart + p.dataBytes ||
            plan.start !== p.dataStart || plan.end > p.dataStart + p.dataBytes ||
            plan.tableStart !== p.tableStart || plan.memory !== p.memory) throw Error("reservation")
        const mod = await WebAssembly.compile(files[name + ".wasm"])
        const imports = WebAssembly.Module.imports(mod), exports = WebAssembly.Module.exports(mod)
        if (exports.length !== 1 || exports[0].name !== plan.entry || exports[0].kind !== "function" ||
            imports.length !== plan.functions.length + 1) throw Error("interface")
        const env = Object.create(null)
        for (const [i, item] of imports.entries()) {
            const symbol = i ? plan.functions[i - 1] : p.memory
            if (item.name !== symbol || item.module !== "env" || item.kind !== (i ? "function" : "memory") ||
                !Object.hasOwn(b, symbol)) throw Error("unexpected binding " + item.name)
            env[symbol] = b[symbol]
        }
        const guest = (await WebAssembly.instantiate(mod, {env})).exports
        const run = row => guest[plan.entry](...row)
        const out = []
        for (const row of rows) {
            const actual = run(row)
            const expected = [0,1,2].map(i => oracle.control(...row, i))
            if (actual.length !== 3 || actual.some((v,i) => v !== expected[i])) {
                throw Error(JSON.stringify({name, row, actual, expected}))
            }
            out.push(...actual)
        }
        if (name === "Edited") {
            // A diagnostic leaves the same instance callable.
            const kept = files["Retained.wasm"], edited = files["Edited.wasm"]
            const editedBytes = new Uint8Array(edited)
            if (kept.byteLength !== edited.byteLength ||
                !new Uint8Array(kept).every((v, i) => v === editedBytes[i])) throw Error("rollback")
            if (run(rows[0]).some((v,i) => v !== out[i])) throw Error("stale result")
        }
        if (b.refusal() || memory.buffer.byteLength > p.maximumPages * 65536) throw Error("runtime")
        result[name] = out
    }
    if (result.Initial.every((x,i) => x === result.Edited[i])) throw Error("unchanged")
    return result
}

// Untrusted execution is interruptible even for a module that never calls out.
function loop() {
    const wasm = new Uint8Array([0,97,115,109,1,0,0,0, 1,4,1,96,0,0, 3,2,1,0,
        7,7,1,3,114,117,110,0,0, 10,9,1,7,0,3,64,12,0,11,11])
    new WebAssembly.Instance(new WebAssembly.Module(wasm), {}).exports.run()
    throw Error("loop returned")
}

const fs = require("node:fs")
const {Worker} = require("node:worker_threads")
const assert = require("node:assert/strict")
const digest = b => require("node:crypto").createHash("sha256").update(b).digest("hex")

async function nodeTest(files, exercise) {
    const script = "const {parentPort,workerData}=require('node:worker_threads');(" +
        exercise.toString() + ")(workerData,v=>{parentPort.postMessage(v);(" + loop.toString() +
        ")()}).then(v=>{parentPort.postMessage(v);(" + loop.toString() + ")()})"
    const worker = new Worker(script, {eval: true, workerData: files})
    return new Promise((resolve, reject) => {
        const watchdog = setTimeout(() => { worker.terminate(); reject(Error("timeout")) }, 15000)
        worker.once("error", error => { clearTimeout(watchdog); reject(error) })
        worker.once("message", values => {
            setTimeout(async () => {
                const status = await worker.terminate()
                clearTimeout(watchdog)
                if (status !== 1) reject(Error("expected cancellation"))
                else resolve(values)
            }, 50)
        })
    })
}

async function browserTest(files, exercise) {
    const browser = await require("playwright-core").chromium.launch({executablePath: process.env.CHROMIUM})
    try {
        const page = await browser.newPage()
        await page.route("**/*", route => {
            const u = new URL(route.request().url()), name = u.pathname.slice(1)
            if (u.origin !== "http://localhost") return route.abort()
            if (!name) return route.fulfill({body: "<body></body>", contentType: "text/html"})
            if (!Object.hasOwn(files, name)) return route.abort()
            return route.fulfill({body: files[name], contentType: "application/octet-stream"})
        })
        await page.goto("http://localhost/")
        return await page.evaluate(async ({names, body}) => {
            const files = {}
            for (const name of names) files[name] = await (await fetch("/" + name)).arrayBuffer()
            const url = URL.createObjectURL(new Blob([body], {type: "text/javascript"}))
            const worker = new Worker(url)
            try {
                return await new Promise((resolve, reject) => {
                    const watchdog = setTimeout(() => reject(Error("timeout")), 15000)
                    worker.onmessage = event => {
                        clearTimeout(watchdog)
                        setTimeout(() => { worker.terminate(); resolve(event.data) }, 50)
                    }
                    worker.onerror = e => { clearTimeout(watchdog); reject(Error(e.message)) }
                    worker.postMessage(files, Object.values(files))
                })
            } finally {
                worker.terminate()
                URL.revokeObjectURL(url)
            }
        }, {names: Object.keys(files), body: "onmessage=e=>(" + exercise.toString() +
            ")(e.data,v=>{postMessage(v);(" + loop.toString() +
            ")()}).then(v=>{postMessage(v);(" + loop.toString() + ")()}).catch(e=>{throw e})"})
    } finally { await browser.close() }
}

async function main() {
    const owned = !!JSON.parse(fs.readFileSync("profile.json")).owned
    const clients = owned ? ["Walnut", "Oak", "Layer", "EditedLayer", "Coat"] : ["Initial", "Edited", "Raw"]
    const names = ["build.wasm", "profile.json", "Retained.wasm", ...clients.flatMap(
        n => [n + ".wasm", n + ".stock.wasm", n + ".bindings"])]
    if (owned) names.push("counted.wasm", "ledger.wasm")
    const generated = !!JSON.parse(fs.readFileSync("profile.json")).generated
    if (generated) {
        for (const name of ["NativeOak", "ImportedSpruce"]) {
            names.push(name + ".wasm", name + ".bindings")
            clients.push(name)
        }
        names.push("ImportedSpruce.stock.wasm")
    }
    const files = Object.fromEntries(names.map(n => [n, fs.readFileSync(n)]))
    const profile = JSON.parse(files["profile.json"])
    assert.equal(digest(files["build.wasm"]), profile.baseSHA256)
    // Independently check the framed identity, including the exact index bytes.
    const fields = [profile.target, profile.language, profile.abi, profile.baseSHA256, digest(files["profile.json"])]
    const frame = fields.flatMap(s => {
        const field = Buffer.from(s)
        assert.ok(field.length < 128) // Single-byte ULEB lengths for this release.
        return [Buffer.from([field.length]), field]
    })
    assert.equal(digest(Buffer.concat(frame)), process.argv[2])
    for (const name of clients) {
        const bindings = JSON.parse(files[name + ".bindings"])
        assert.equal(bindings.profile, process.argv[2])
        assert.equal(bindings.digest, digest(files[name + ".wasm"]))
    }
    assert.deepEqual(files[clients[1] + ".wasm"], files["Retained.wasm"])
    if (owned) require("./Audit.cjs")(files["ledger.wasm"])
    const check = owned ? require("./Static.cjs") : exercise
    const node = await nodeTest(files, check)
    const web = await browserTest(files, check)
    assert.deepEqual(web, node)
    if (generated) console.log("Generated SDK properties and typed calls matched stock", node.Generated)
    if (profile.callbacks) {
        const probes = ["Zero", "Once", "Twice", "Nested", "Limit", "Exhaust"]
        const bundle = {"build.wasm": files["build.wasm"], "profile.json": files["profile.json"],
            "ledger.wasm": files["ledger.wasm"], "Callbacks.stock.wasm": fs.readFileSync("Callbacks.stock.wasm")}
        if (profile.abi === "swift-wasm-scene-v1") {
            probes.push("Original", "Moved", "Kept", "Restored")
            for (const name of ["Original", "Moved"]) {
                bundle[name + ".stock.wasm"] = fs.readFileSync(name + ".stock.wasm")
            }
        }
        for (const name of probes) {
            const plan = fs.readFileSync(name + ".bindings"), code = fs.readFileSync(name + ".wasm")
            assert.equal(JSON.parse(plan).profile, process.argv[2])
            assert.equal(JSON.parse(plan).digest, digest(code))
            bundle[name + ".bindings"] = plan
            bundle[name + ".wasm"] = code
        }
        if (bundle["Kept.wasm"]) {
            assert.deepEqual(bundle["Kept.wasm"], bundle["Moved.wasm"])
            assert.deepEqual(bundle["Restored.wasm"], bundle["Original.wasm"])
        }
        const callbacks = require("./Callbacks.cjs")
        const counts = await nodeTest(bundle, callbacks)
        assert.deepEqual(await browserTest(bundle, callbacks), counts)
        console.log("Scoped callbacks matched stock in Node and Chromium, 1000 rounds", JSON.stringify(counts))
    }
    if (owned) console.log("Node and Chromium matched stock materials, once counts, lifetimes and cancellation",
        "1000 rounds, baseline blocks/objects and new blocks/objects", node.counts)
    else console.log("Node and Chromium matched", node.Initial.length * 3, "component bit patterns and cancelled the loop")
}
main().catch(error => { console.error(error); process.exitCode = 1 })
