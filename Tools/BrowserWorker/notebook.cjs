const fs = require("node:fs");
const assert = require("node:assert/strict");

module.exports = async function notebook(page) {
    const {edits, ...fixture} = JSON.parse(fs.readFileSync("notebook.json", "utf8"));
    const inputs = edits.map(({data, typeChecking}) => ({data, typeChecking}));
    const images = await page.evaluate(async ({manifest, paths, files, resource, inputs}) => {
        const {FTLSCompiler} = await import("/compiler.js");
        const compiler = new FTLSCompiler();
        function check(ok, reason = "Notebook result mismatch") { if (!ok) throw Error(reason); }
        function draw(guest, expected) {
            const n = guest.ftls_plan3();
            const b = new DataView(guest.memory.buffer, 16384, n);
            check(b.getUint32(0,true) === 0x33565446 && b.getUint32(8,true) === n);
            let labels = 0, p = 16;
            for (let i = 0; i < b.getUint16(6,true); i++) {
                const op = b.getUint8(p), arity = b.getUint8(p+1), length = b.getUint16(p+2,true);
                p += 12;
                if (op === 5) {
                    check(arity === 1 && b.getBigUint64(p,true) === 1n); // verbatim String
                    const bytes = new Uint8Array(b.buffer,b.byteOffset+p+8,length);
                    check(new TextDecoder("utf-8",{fatal:true}).decode(bytes) === expected);
                    labels++;
                }
                p += 8*arity + length;
            }
            check(labels === 1 && p === n);
        }
        try {
            const project = {version:1, identity:"notebook", product:"MyApp", output:"snapshot",
                manifest, paths, resourcePaths:[resource], withheldPaths:["Editor.swift"]};
            const {selection, diagnostic} = await compiler.describeProduct(project);
            check(selection, diagnostic);
            check(selection.targets.map(t => t.name).join() === "ProjectLibrary,MyApp");
            const mistakes = [
                [1, source => source + "}"],
                [1, source => source.replace("Greeting.message","Greeting.missing")],
                [0, source => source.replace("return message","return message.uppercased()")],
            ];
            const labels = ["Hello", "☃ é e\u0301", "\0\n\rA", "Welcome", "", "Hello"];
            const images = [];
            let active;
            for (const {data, typeChecking} of inputs) {
                const resources = [{target:"ProjectLibrary", path:resource, data}];
                const build = files => compiler.compileProduct(project, selection, {files, resources}, {typeChecking});
                if (active && mistakes.length) {
                    const [index, edit] = mistakes.shift();
                    const broken = structuredClone(files);
                    broken[index].source = edit(broken[index].source);
                    const miss = await build(broken);
                    check(miss.diagnostic?.includes(files[index].path) && !miss.wasm && !miss.resources);
                    draw(active.guest, active.expected);
                }
                const next = await build(files);
                check(next.wasm, next.diagnostic);
                check(next.resources.length === 1 && next.resources[0].data === data);
                const {instance} = await WebAssembly.instantiate(next.wasm);
                const expected = labels[images.length % labels.length];
                draw(instance.exports, expected);
                active = {guest:instance.exports, expected};
                images.push(Array.from(next.wasm));
            }
            check(!mistakes.length);
            return images;
        } finally { compiler.close(); }
    }, {...fixture, inputs});
    assert.equal(images.length, 12);
    images.forEach((bytes, i) => assert.deepEqual(Buffer.from(bytes), Buffer.from(edits[i].wasm,"base64")));
    console.log("Notebook matched 12 native images and retained the last screen through three invalid edits.");
};
