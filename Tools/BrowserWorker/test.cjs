const {chromium} = require("playwright-core");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");

async function check() {
    const server = http.createServer((req, res) => {
        const types = {"/worker.js":"text/javascript", "/ftls.wasm":"application/wasm"};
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
        const results = await page.evaluate(async () => {
            const worker = new Worker("/worker.js");
            const receive = () => new Promise((resolve, reject) => {
                const timer = setTimeout(() => reject(Error("worker timeout")), 30000);
                worker.onerror = e => { clearTimeout(timer); reject(Error(e.message)); };
                worker.onmessage = ({data}) => {
                    clearTimeout(timer);
                    if (data.fatal) reject(Error(data.fatal));
                    else resolve(data);
                };
            });
            try {
                if (!(await receive()).ready) throw Error("expected ready");
                let radius;
                const outputs = [];
                for (const body of ["base + t", "base + t * 2.0", "base + typo", "base - t"]) {
                    const next = receive();
                    worker.postMessage("func radius(_ base: Float, _ t: Float) -> Float { " + body + " }");
                    const result = await next;
                    if (result.wasm) {
                        const {instance} = await WebAssembly.instantiate(result.wasm);
                        radius = instance.exports.radius;
                    }
                    outputs.push([radius(4, 0.5), result.diagnostic || ""]);
                }
                return outputs;
            } finally { worker.terminate(); }
        });
        console.log(results);
        assert.deepEqual(results.map(row => row[0]), [4.5, 5, 5, 3.5]);
        assert.match(results[2][1], /error:.*typo/);
        console.log("Worker compiled and ran scalar edits, retained the previous function on error and recovered.");
    } finally {
        server.close();
        await browser.close();
    }
}
check().catch(error => { console.error(error); process.exitCode = 1; });
