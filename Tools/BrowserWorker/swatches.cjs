// The same Package.swift and inputs drive SwiftPM, native FTLS and this Worker.
const fs = require("node:fs");
const assert = require("node:assert/strict");

module.exports = async function swatches(page) {
    const paths = ["Sources/Paint/Count.swift", "Sources/PrintCount/main.swift"];
    const resourcePaths = ["Sources/Paint/Resources/Palette/Dark/Ink.txt",
        "Sources/Paint/Resources/Palette/Light/Ink.txt", "Sources/PrintCount/Resources/Caption.txt"];
    const manifest = fs.readFileSync("Swatches/Package.swift", "utf8");
    const root = {version:1, identity:"swatches", paths, resourcePaths, manifest};
    const grants = [];
    await page.exposeFunction("swatchInputs", (selected, copies) => {
        const app = selected.length === 2;
        assert.deepEqual(selected, app ? paths : paths.slice(0,1));
        assert.deepEqual(copies.map(c => c.path), app ? resourcePaths : resourcePaths.slice(0,2));
        grants.push(selected.length);
        return {
            files:selected.map(path => ({path,source:fs.readFileSync("Swatches/" + path,"utf8")})),
            resources:copies.map(({target,path}) => ({target,path,data:fs.readFileSync("Swatches/" + path,"base64")}))
        };
    });
    const report = await page.evaluate(async root => {
        const {FTLSCompiler} = await import("./compiler.js");
        const c = new FTLSCompiler();
        try {
            async function build(product, output, edit) {
                const project = {...root, product, output};
                const info = await c.describeProduct(project);
                if (info.diagnostic) throw Error(info.diagnostic);
                const result = await c.compileProduct(project, info.selection, async (sources,copies) => {
                    const delivery = await window.swatchInputs(sources, copies);
                    if (edit) delivery.resources[0].data = btoa("Amber\n");
                    return delivery;
                });
                if (result.diagnostic) throw Error(result.diagnostic);
                return result;
            }
            const lib = await build("SwatchKit","library");
            const command = await build("Report","command");
            const edited = await build("Report","command",true);
            const restored = await build("Report","command");
            const module = await WebAssembly.compile(lib.wasm);
            const count = new WebAssembly.Instance(module).exports.count;
            function run(bytes) {
                const output = [];
                const write = (fd,ptr,n,out) => {
                    if (fd !== 1 || n !== 1) throw Error("unexpected stream or vector");
                    const view = new DataView(memory.buffer);
                    const start = view.getUint32(ptr,true), size = view.getUint32(ptr+4,true);
                    output.push(...new Uint8Array(memory.buffer,start,size));
                    view.setUint32(out,size,true);
                    return 0;
                };
                const app = new WebAssembly.Module(bytes);
                const {memory,_start} = new WebAssembly.Instance(app,{wasi_snapshot_preview1:{fd_write:write}}).exports;
                _start();
                return new TextDecoder("utf-8",{fatal:true}).decode(Uint8Array.from(output));
            }
            const builds = [command,edited,restored];
            return {counts:[count(7),count(0)], outputs:builds.map(b => run(b.wasm)),
                    copies:[lib,...builds].map(b => b.resources),
                    images:[lib,...builds].map(b => Array.from(b.wasm))};
        } finally { c.close(); }
    }, root);
    assert.deepEqual(grants, [1,2,2,2]);
    assert.deepEqual(report.counts,[29,1]);
    assert.deepEqual(report.outputs,Array(3).fill("Swatches\n29\n1\n"));
    const entry = (target,path,text) => ({package:"swatches",target,path,data:Buffer.from(text).toString("base64")});
    const files = [entry("Paint","Palette/Dark/Ink.txt","Mint\n"),
                   entry("Paint","Palette/Light/Ink.txt","Indigo\n"),
                   entry("PrintCount","Caption.txt","Hello")];
    assert.deepEqual(report.copies,[files.slice(0,2),files,[entry("Paint","Palette/Dark/Ink.txt","Amber\n"),...files.slice(1)],files]);
    assert.deepEqual(report.images[2],report.images[1]);
    assert.deepEqual(report.images[3],report.images[1]);
    console.log("SwatchKit and Report ran with target-scoped copies, edits and restoration");
    return report;
};
