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
            if (data.selection) pending.resolve({selection: data.selection});
            else if (data.commandStatusOffset !== undefined) {
                pending.resolve({wasm: data.wasm, commandStatusOffset: data.commandStatusOffset});
            }
            else pending.resolve(data.wasm ? {wasm: data.wasm} : {diagnostic: data.diagnostic});
        };
    }

    #post(pending) {
        try { this.#worker.postMessage(pending.request); }
        catch (error) {
            this.#waiting.delete(pending.request.id);
            pending.reject(error);
        }
    }

    compile(source, {entry, fuel, fuelPerCall, liveView, sharedView, floatBatch, modifiers} = {}) {
        return this.#request({source, entry, fuel, fuelPerCall, liveView, sharedView, floatBatch, modifiers});
    }

    compilePackage(project, options = {}) {
        return this.#request({project, packageOptions:options});
    }

    describeProduct(project) {
        return this.#request({productRequest:{describe:true, project}});
    }

    compileProduct(project, selection, files, options = {}) {
        return this.#request({productRequest:{describe:false, project, selection, files, options}});
    }

    #request(payload) {
        return new Promise((resolve, reject) => {
            if (!this.#worker) throw Error("Compiler closed");
            const request = structuredClone({id: ++this.#next, ...payload});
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

// The schema belongs to the host. Compile and decode against the same
// snapshot even when a caller changes its configuration during an edit.
export async function prepareModifiers(compiler, source, schema, {fuel = 1} = {}) {
    const {version, module, receiver, entry, methods, floatInputs = []} = structuredClone(schema);
    if (!Number.isInteger(version) || version < 1 || version > 0xffffffff ||
        !Array.isArray(methods) || !methods.length || methods.length > 128)
        throw Error("Invalid modifier schema");
    const modifiers = [String(version), module, receiver, entry];
    if (!Array.isArray(floatInputs) || floatInputs.length > 16) throw Error("Invalid modifier inputs");
    if (floatInputs.length) modifiers.push("$inputs", String(floatInputs.length), ...floatInputs);
    for (const method of methods) {
        const parameters = method.parameters ?? [];
        if (!Array.isArray(parameters) || parameters.length > 6) throw Error("Invalid modifier parameters");
        modifiers.push(method.module, method.name, String(parameters.length));
        for (const {label, type, hasDefault = false} of parameters) {
            if (typeof hasDefault !== "boolean") throw Error("Invalid parameter default");
            modifiers.push(label, type, String(hasDefault));
        }
    }
    const {wasm, diagnostic} = await compiler.compile(source, {modifiers, fuel});
    if (diagnostic) throw Error(diagnostic);
    const compiled = await WebAssembly.compile(wasm);
    const apply = floatInputs.length ? "ftls_apply2" : "ftls_apply1";
    const evaluate = (snapshot = {}) => {
        const values = floatInputs.map(name => {
            const value = snapshot[name];
            if (!Object.hasOwn(snapshot, name) || typeof value !== "number" || !Number.isFinite(Math.fround(value)))
                throw Error("Expected a finite Float for " + name);
            return value;
        });
        const guest = new WebAssembly.Instance(compiled).exports;
        if (guest[apply]?.length !== values.length) throw Error("Unexpected modifier signature");
        const header = guest[apply](...values);
        return {version, operations:decodeModifiers(guest.ftls_ops1, header, version, methods)};
    };
    return {version, wasm, evaluate};
}

export async function compileModifiers(compiler, source, schema, options) {
    const candidate = await prepareModifiers(compiler, source, schema, options);
    return {...candidate.evaluate(), wasm:candidate.wasm};
}

function decodeModifiers(ftls_ops1, header, version, methods) {
    const count = Number(header & 0xffffffffn);
    if (Number(BigInt.asUintN(32, header >> 32n)) !== version || count > 64 ||
        ftls_ops1.buffer.byteLength !== 65536) throw Error("Unexpected modifier interface");
    const view = new DataView(ftls_ops1.buffer);
    const operations = [];
    for (let i = 0; i < count; ++i) {
        const base = i * 32;
        const method = methods[view.getUint32(base, true) - 1];
        const mask = view.getUint32(base + 4, true);
        if (!method || mask >>> (method.parameters?.length ?? 0)) throw Error("Invalid modifier record");
        const args = Object.create(null);
        for (const [j, p] of (method.parameters ?? []).entries()) {
            if (!(mask & (1 << j))) {
                if (!p.hasDefault) throw Error("Missing modifier argument");
                continue;
            }
            const offset = base + 8 + 4 * j;
            const value = p.type === "Int" ? view.getInt32(offset, true) : view.getFloat32(offset, true);
            if (!Number.isFinite(value)) throw Error("Nonfinite modifier argument");
            args[p.label] = value;
        }
        operations.push({name:method.name, module:method.module, arguments:args});
    }
    return operations;
}
