// Run with Node, or pass this function to page.evaluate in Chromium.
async function checkRadius(input) {
    const {module, instance} = await WebAssembly.instantiate(Uint8Array.from(input));
    const exports = WebAssembly.Module.exports(module);
    if (WebAssembly.Module.imports(module).length !== 0 ||
        exports.length !== 1 || exports[0].name !== "radiusV1" || exports[0].kind !== "function")
        throw Error("unexpected interface");
    const radius = instance.exports.radiusV1;
    if (radius.length !== 4) throw Error("unexpected arity");
    const bits = [];
    for (let i = 0; i <= 512; i++) {
        const r = radius(i / 512, 1.25, 0.625, 0.375);
        bits.push(new Uint32Array(Float32Array.of(r).buffer)[0]);
    }
    for (let i = 513; i < 4096; i++) radius(0, 2, 1, 1);
    for (let i = 0; i < 2; i++) {
        try {
            radius(0.5, 2, 1, 1);
            throw Error("exhausted fuel did not trap");
        } catch (e) {
            if (!(e instanceof WebAssembly.RuntimeError)) throw e;
        }
    }
    const fresh = await WebAssembly.instantiate(module);
    if (fresh.exports.radiusV1(0.5, 2, 1, 1) !== 2.5) throw Error("new instance failed");
    return bits;
}
module.exports = checkRadius;
if (require.main === module) {
    checkRadius(require("node:fs").readFileSync(process.argv[2] || "Radius.wasm"))
        .then(bits => console.log(bits.join("\n")));
}
