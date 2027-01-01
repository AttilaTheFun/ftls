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
            else if (data.wasm) {
                const result = {wasm:data.wasm};
                if (data.commandStatusOffset !== undefined) result.commandStatusOffset = data.commandStatusOffset;
                if (data.resources) result.resources = data.resources;
                pending.resolve(result);
            }
            else pending.resolve({diagnostic: data.diagnostic});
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
        // Discovery sends only a manifest and an inventory. In particular
        // never forward embedded source records in an invalid request.
        project = structuredClone(project);
        if (Array.isArray(project?.resourcePaths) && project.resourcePaths.length > 1024) {
            const paths = project.resourcePaths;
            const folders = new Map();
            let high = 0, largest = ".";
            for (const name of paths) {
                if (typeof name !== "string") return Promise.resolve({diagnostic:"Invalid non-Swift file name"});
                const first = name.slice(0,1024);
                const slash = first.indexOf("/");
                const folder = slash < 0 ? "." : first.slice(0,slash);
                const count = (folders.get(folder) || 0) + 1;
                folders.set(folder,count);
                if (count > high) { high = count; largest = folder; }
            }
            return Promise.resolve({diagnostic:"Package.swift:1:1: error: received " + paths.length +
                " non-Swift names, limit 1024. '" + largest + "' accounts for " + high});
        }
        if (!productInventory(project)) {
            return Promise.resolve({diagnostic:"Invalid local Swift product request"});
        }
        return this.#request({productRequest:{describe:true, project}});
    }

    async compileProduct(project, selection, files, options = {}) {
        // A caller can edit these objects while the Worker is resolving the
        // manifest. Keep one immutable-by-ownership request across both steps.
        const load = typeof files === "function" ? files : null;
        const input = structuredClone({project, selection, files:load ? null : files, options});
        const current = await this.describeProduct(input.project);
        if (!current.selection) return current;
        const grant = current.selection;
        const supplied = input.selection;
        if (!sameProduct(grant.platforms, supplied?.platforms)) {
            return {diagnostic:"Package.swift:1:1: error: platform metadata changed since product selection"};
        }
        if (!sameProduct(grant.unassignedPaths, supplied?.unassignedPaths)) {
            return {diagnostic:"Package.swift:1:1: error: unassigned paths changed since product selection"};
        }
        // Before multiple roots, a complete postorder implied one root.
        if (!grant.roots && supplied && Object.hasOwn(supplied, "roots")) {
            grant.roots = [grant.targets.at(-1).name];
        }
        if (!sameProduct(grant, supplied)) {
            return {diagnostic:"Package.swift:1:1: error: package selections disagree"};
        }
        if (this.closed) throw Error("Compiler closed");
        const paths = grant.targets.flatMap(target => target.paths);
        if (grant.resources) {
            const delivery = load ? structuredClone(await load([...paths], structuredClone(grant.resources))) : input.files;
            if (!delivery || Object.getPrototypeOf(delivery) !== Object.prototype ||
                Object.keys(delivery).length !== 2 || !Object.hasOwn(delivery, "files") ||
                !Object.hasOwn(delivery, "resources")) {
                const first = grant.resources[0];
                return {diagnostic:"Expected copied resource for target '" + first.target + "' at '" + first.path + "'"};
            }
            if (Array.isArray(delivery.resources) && delivery.resources.length > 128) {
                return {diagnostic:"Expected at most 128 resource files"};
            }
            const requested = new Map(grant.resources.map(copy => [copy.path, copy.target]));
            if (!denseList(delivery.resources, grant.resources.length) ||
                delivery.resources.length !== grant.resources.length ||
                !delivery.resources.every(file => file && Object.getPrototypeOf(file) === Object.prototype &&
                    Object.keys(file).length === 3 && typeof file.data === "string" &&
                    typeof file.target === "string" && requested.get(file.path) === file.target &&
                    requested.delete(file.path))) {
                return {diagnostic:"Expected exactly the selected resource files"};
            }
            input.files = delivery.files;
            input.resources = delivery.resources;
        } else if (load) input.files = structuredClone(await load([...paths]));
        const allowed = new Set(paths);
        if (!denseList(input.files, paths.length) || input.files.length !== paths.length ||
            !input.files.every(file => file && Object.getPrototypeOf(file) === Object.prototype &&
                Object.keys(file).length === 2 && typeof file.source === "string" && allowed.delete(file.path))) {
            return {diagnostic:"Expected exactly the selected Swift files"};
        }
        return this.#request({productRequest:{describe:false, ...input}});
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

function denseList(value, max) {
    if (!Array.isArray(value) || value.length > max || Object.keys(value).length !== value.length) return false;
    for (let i = 0; i < value.length; i++) if (!Object.hasOwn(value, i)) return false;
    return true;
}

function productInventory(value) {
    const names = (list, max) => denseList(list, max) && list.every(name => typeof name === "string");
    return value && Object.getPrototypeOf(value) === Object.prototype &&
        Object.keys(value).length === 6 + Number(Object.hasOwn(value, "resourcePaths")) +
                                          Number(Object.hasOwn(value, "withheldPaths")) &&
        (!Object.hasOwn(value, "resourcePaths") || names(value.resourcePaths, 1024)) &&
        (!Object.hasOwn(value, "withheldPaths") || names(value.withheldPaths, 1)) &&
        value.version === 1 && typeof value.identity === "string" && typeof value.product === "string" &&
        typeof value.output === "string" && typeof value.manifest === "string" &&
        names(value.paths, 64);
}

// Walk the fixed-depth description returned by the compiler. Key order
// in records is irrelevant. Array order and every spelling must agree.
function sameProduct(expected, supplied) {
    if (expected === undefined || typeof expected !== "object") return expected === supplied;
    if (Array.isArray(expected)) {
        return denseList(supplied, expected.length) && expected.length === supplied.length &&
            expected.every((item, i) => sameProduct(item, supplied[i]));
    }
    const keys = Object.keys(expected);
    return supplied && Object.getPrototypeOf(supplied) === Object.prototype &&
        keys.length === Object.keys(supplied).length &&
        keys.every(key => Object.hasOwn(supplied, key) && sameProduct(expected[key], supplied[key]));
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
