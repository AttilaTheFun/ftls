// Run exactly the same checks on the ordinary and instrumented images.
async function verify(bytes, ledger) {
    const module = await WebAssembly.compile(bytes)
    if (WebAssembly.Module.imports(module).length) throw Error("unexpected host import")
    const e = new WebAssembly.Instance(module).exports
    e._initialize()
    if (e.seal() !== 1 || e.check() !== 1) throw Error("stock owner failed")
    // Warm the runtime once. Freeing or reallocating any baseline block
    // traps, even when a new block would reuse its address.
    if (ledger) e.markBaseline()
    const blocks = e.liveBlocks?.(), objects = e.liveObjects?.()
    for (let i = 0; i < 64; ++i) {
        const before = e.allocatedBlocks?.(), created = e.allocatedObjects?.()
        if (e.check() !== 1 || e.refusal()) throw Error("owner failed on repeat " + i)
        if (ledger && (e.liveBlocks() !== blocks || e.liveObjects() !== objects ||
            e.allocatedBlocks() <= before || e.allocatedObjects() - created < 64)) {
            throw Error("unbalanced or inactive ledger on repeat " + i)
        }
    }
    return ledger ? {blocks, objects} : {}
}

if (require.main === module) {
    const run = async () => {
        for (const name of ["Owner", "Ledger"]) {
            const bytes = require("node:fs").readFileSync(name + ".wasm")
            const result = await verify(bytes, name === "Ledger")
            console.log(name, bytes.length, require("node:zlib").gzipSync(bytes).length, result)
        }
    }
    run().catch(error => { console.error(error); process.exitCode = 1 })
}
module.exports = verify
