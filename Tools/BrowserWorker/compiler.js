// A single Worker owns the Swift runtime. Each request gets its own
// generated module or source diagnostic. Worker failures reject all waiters.
export class FTLSCompiler {
    #worker;
    #waiting = new Map();
    #ready = false;
    #next = 0;

    constructor(url = new URL("./worker.js", import.meta.url)) {
        this.#worker = new Worker(url);
        this.#worker.onerror = event => this.close(new Error(event.message));
        this.#worker.onmessageerror = () => this.close(new Error("Invalid compiler reply"));
        this.#worker.onmessage = ({data}) => {
            if (data.fatal) return this.close(new Error(data.fatal));
            if (data.ready) {
                this.#ready = true;
                for (const pending of this.#waiting.values()) this.#post(pending);
                return;
            }
            const pending = this.#waiting.get(data.id);
            if (!pending) return;
            this.#waiting.delete(data.id);
            pending.resolve(data.wasm ? {wasm: data.wasm} : {diagnostic: data.diagnostic});
        };
    }

    #post(pending) {
        try { this.#worker.postMessage(pending.request); }
        catch (error) {
            this.#waiting.delete(pending.request.id);
            pending.reject(error);
        }
    }

    compile(source, {entry, fuel, liveView, floatBatch} = {}) {
        return new Promise((resolve, reject) => {
            if (!this.#worker) throw Error("Compiler closed");
            const request = structuredClone({id: ++this.#next, source, entry, fuel, liveView, floatBatch});
            const pending = {request, resolve, reject};
            this.#waiting.set(request.id, pending);
            if (this.#ready) this.#post(pending);
        });
    }

    get closed() { return !this.#worker; }

    close(error = new Error("Compiler closed")) {
        this.#worker?.terminate();
        this.#worker = null;
        for (const pending of this.#waiting.values()) pending.reject(error);
        this.#waiting.clear();
    }
}

// Compile ordinary scalar Swift. The host selects which successful
// candidate and complete result to publish between scene evaluations.
export async function compileFloatBatch(compiler, source, {name, arity, fuel = 1000000}) {
    if (!Number.isInteger(arity) || arity < 1 || arity > 16) throw RangeError("Invalid Float arity");
    const entry = {name, parameters: Array(arity).fill("Float"), result: "Float"};
    const {wasm, diagnostic} = await compiler.compile(source, {entry, floatBatch:true, fuel});
    if (diagnostic) throw Error(diagnostic);
    const module = await WebAssembly.compile(wasm);
    const capacity = Math.floor(32768 / (arity + 1));
    const littleEndian = new Uint8Array(Uint16Array.of(1).buffer)[0] === 1;
    return {
        module, capacity,
        evaluate(rows) {
            if (!(rows instanceof Float32Array) || rows.length % arity !== 0 || rows.length / arity > capacity)
                throw RangeError("Expected complete Float rows within batch capacity");
            // New memory and fuel per evaluation. Never expose a partial result.
            const {ftls_io1, ftls_map1} = new WebAssembly.Instance(module).exports;
            const count = rows.length / arity;
            const buffer = ftls_io1.buffer;
            const view = new DataView(buffer);
            if (littleEndian) new Float32Array(buffer).set(rows);
            else for (let i = 0; i < rows.length; ++i) view.setFloat32(i * 4, rows[i], true);
            const offset = ftls_map1(count);
            if (offset !== rows.byteLength) throw Error("Invalid batch output offset");
            if (littleEndian) return new Float32Array(buffer, offset, count).slice();
            const output = new Float32Array(count);
            for (let i = 0; i < count; ++i) output[i] = view.getFloat32(offset + i * 4, true);
            return output;
        },
    };
}
