// Self-contained for the smoke test. The compiler has no filesystem,
// arguments or environment. Only clocks and random bytes are provided.
let runtime, output;
function bytes(ptr, count) {
    return new Uint8Array(runtime.memory.buffer, ptr, count);
}
function view() {
    return new DataView(runtime.memory.buffer);
}
function empty(count, size) {
    view().setUint32(count, 0, true);
    view().setUint32(size, 0, true);
    return 0;
}
const badFD = () => 8;
const wasi = {
    args_get: () => 0, args_sizes_get: empty,
    environ_get: () => 0, environ_sizes_get: empty,
    fd_prestat_get: badFD, fd_prestat_dir_name: badFD, fd_close: badFD,
    fd_fdstat_get: badFD, fd_seek: badFD, fd_read: badFD, path_open: badFD,
    fd_write(fd, iov, count, written) {
        if (fd !== 1 && fd !== 2) return badFD();
        let total = 0;
        for (let i = 0; i < count; ++i, iov += 8) {
            const length = view().getUint32(iov + 4, true);
            const text = new TextDecoder().decode(bytes(view().getUint32(iov, true), length));
            console.warn(text);
            total += length;
        }
        view().setUint32(written, total, true);
        return 0;
    },
    random_get(ptr, length) {
        for (let i = 0; i < length; i += 65536) {
            crypto.getRandomValues(bytes(ptr + i, Math.min(65536, length - i)));
        }
        return 0;
    },
    poll_oneoff: () => 52, // ENOSYS
    clock_res_get(clock, ptr) {
        view().setBigUint64(ptr, 1000000n, true);
        return 0;
    },
    clock_time_get(clock, precision, ptr) {
        const ns = clock === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.floor(performance.now() * 1e6));
        view().setBigUint64(ptr, ns, true);
        return 0;
    },
    proc_exit(code) { throw Error("WASI exit " + code); }
};

async function boot() {
    const response = await fetch("ftls.wasm");
    if (!response.ok) throw Error(response.statusText);
    const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {
        wasi_snapshot_preview1: wasi,
        ftls: { output(ptr, count) { output = bytes(ptr, count).slice(); } },
    });
    runtime = instance.exports;
    runtime._initialize();
    self.postMessage({ready:true});
}

// Version 1 is a complete resolved project. No paths are opened, no
// manifest code is evaluated, and no module is fetched by this Worker.
function encodePackage(project, checking) {
    function require(value) {
        if (!value) throw Error("Invalid resolved Swift package");
    }
    function text(value, empty = false) {
        require(typeof value === "string" && (empty || value) &&
                !value.includes("\0") && value.isWellFormed());
        return value;
    }
    function shape(value, allowed) {
        require(value && Object.keys(value).every(key => allowed.includes(key)));
    }
    function encode(fields) {
        // Bound the joined text before allocating its encoded copy.
        if (fields.reduce((n, field) => n + String(field).length + 1, -1) > 262144)
            throw Error("Swift package exceeds 256 KiB");
        const bytes = new TextEncoder().encode(fields.join("\0"));
        if (bytes.length > 262144) throw Error("Swift package exceeds 256 KiB");
        return bytes;
    }
    function addFile(fields, file) {
        shape(file, ["path", "source", "revision"]);
        const path = text(file.path);
        require(!controls.test(path) && !/(?:^|\/)package(?:\.swift$|@swift-)/i.test(path));
        fields.push(text(file.path), text(file.source, true));
    }
    const identity = text(project?.identity);
    const controls = /[\u0000-\u001f\u007f-\u009f]/;
    require(identity !== "." && identity !== ".." && !identity.includes("/") &&
            !identity.includes("\\") && !controls.test(identity));
    if (project.package !== undefined) require(!controls.test(text(project.package)));
    shape(project, ["version", "identity", "package", "product", "entry", "modules"]);
    require(project.version === 1 && Array.isArray(project.modules) &&
            project.modules.length >= 1 && project.modules.length <= 32);
    const modules = new Map(), names = new Set();
    for (const target of project.modules) {
        shape(target, ["id", "moduleName", "kind", "dependencies", "sources"]);
        require(!modules.has(text(target.id)) && !names.has(text(target.moduleName)));
        modules.set(target.id, target.moduleName);
        names.add(target.moduleName);
        require(target.kind === (target.moduleName === project.entry ? "executable" : "library"));
    }
    require(names.has(project.entry));
    const fields = ["1", checking, identity, text(project.product), text(project.entry), modules.size];
    let files = 0;
    for (const target of project.modules) {
        const {dependencies, sources} = target;
        require(Array.isArray(dependencies) && dependencies.length < modules.size &&
                Array.isArray(sources) && sources.length);
        files += sources.length;
        require(files <= 128);
        fields.push(target.moduleName, dependencies.length);
        for (const id of dependencies) {
            require(modules.has(id));
            fields.push(modules.get(id));
        }
        fields.push(sources.length);
        for (const file of sources) addFile(fields, file);
    }
    return encode(fields);
}

// Product v1. Keep unknown fields and unsupported SwiftPM inputs visible
// to the caller. Swift revalidates the graph, paths and byte budgets.
function productPacket(request) {
    const fields = [];
    let length = 0;
    function check(value) {
        if (!value) throw Error("Invalid local Swift product request");
    }
    function record(object, names) {
        check(object && Object.getPrototypeOf(object) === Object.prototype &&
              Object.keys(object).every(name => names.includes(name)));
    }
    function add(value, empty = false) {
        check(typeof value === "string" && (empty || value.length) &&
              (length += value.length + 1) <= 524289 && !value.includes("\0") && value.isWellFormed());
        fields.push(value);
    }
    function list(values, min, max, write = add) {
        check(Array.isArray(values) && values.length >= min && values.length <= max);
        check(Object.keys(values).length === values.length);
        add(String(values.length));
        for (const value of values) write(value);
    }
    const keys = ["version", "identity", "product", "output"];
    function header(value, extra) {
        record(value, [...keys, ...extra]);
        check(value.version === 1 && ["library","snapshot","command"].includes(value.output));
        add("1"); add(value.identity); add(value.product); add(value.output);
    }
    const {project, describe, selection, files, options} = request;
    check(typeof describe === "boolean");
    record(request, describe ? ["project","describe"] : ["project","describe","selection","files","resources","options"]);
    header(project, ["manifest","paths","withheldPaths","resourcePaths"]);
    add(project.manifest, true);
    list(project.paths, 1, 64);
    if (Object.hasOwn(project, "withheldPaths") || Object.hasOwn(project, "resourcePaths")) {
        add("inventory");
        list(Object.hasOwn(project, "withheldPaths") ? project.withheldPaths : [], 0, 1);
        list(Object.hasOwn(project, "resourcePaths") ? project.resourcePaths : [], 0, 1024);
    }
    let fuel = 1000000;
    if (!describe) {
        record(options, ["typeChecking","fuel"]);
        const {typeChecking = "explicit"} = options;
        check(typeChecking === "explicit" || typeChecking === "fast");
        if (options.fuel !== undefined) fuel = options.fuel;
        add(typeChecking);
        header(selection, ["targets","roots","platforms","unassignedPaths","unclaimedPaths","resources"]);
        list(selection.targets, 1, 8, target => {
            record(target, ["name","dependencies","paths"]);
            add(target.name);
            list(target.dependencies, 0, 7);
            list(target.paths, 1, 64);
        });
        if (Object.hasOwn(selection, "roots")) {
            add("roots");
            list(selection.roots, 1, 8);
        }
        list(files, 1, 64, file => {
            record(file, ["path","source"]);
            add(file.path);
            add(file.source, true);
        });
        if (Object.hasOwn(selection, "platforms")) {
            list(selection.platforms, 1, 2, minimum => {
                record(minimum, ["name","version"]);
                add(minimum.name);
                add(minimum.version);
            });
        }
        if (Object.hasOwn(selection, "unassignedPaths")) {
            add("unassigned");
            list(selection.unassignedPaths, 1, 64);
        }
        if (Object.hasOwn(selection, "unclaimedPaths")) {
            add("unclaimed");
            list(selection.unclaimedPaths, 1, 1024);
        }
    }
    const packet = new TextEncoder().encode(fields.join("\0"));
    check(packet.length <= 524288);
    if (!describe && (Object.hasOwn(selection, "resources") || Object.hasOwn(request, "resources"))) {
        return copiedProduct(packet, selection, request.resources, fuel);
    }
    return {packet, fuel, mode:describe ? -5 : -6};
}

// Standard padded base64. Size every file, including the last one, before
// decoding any of them. Empty data is a real file.
function decodedSize(data) {
    const invalid = () => { throw Error("Expected canonical base64 resource data"); };
    if (typeof data !== "string" || data.length % 4) invalid();
    const padding = data.endsWith("==") ? 2 : data.endsWith("=") ? 1 : 0;
    const length = data.length / 4 * 3 - padding;
    if (length > 2097152) throw Error("Resource file exceeds 2 MiB");
    const body = data.slice(0, data.length - padding);
    if (/[^A-Za-z0-9+/]/.test(body)) invalid();
    const final = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".indexOf(body.at(-1));
    if (padding && (final & (padding === 1 ? 3 : 15))) invalid();
    return length;
}

function copiedProduct(main, selection, inputs, fuel) {
    const selected = selection.resources;
    function check(ok) { if (!ok) throw Error("Invalid copied resource grant"); }
    check(Array.isArray(selected) && Array.isArray(inputs));
    if (inputs.length > 128 || selected.length > 128) throw Error("Expected at most 128 resource files");
    check(inputs.length > 0 && inputs.length === selected.length);
    const supplied = new Map();
    for (const file of inputs) {
        check(file && Object.getPrototypeOf(file) === Object.prototype && Object.keys(file).length === 3 &&
              typeof file.path === "string" && !supplied.has(file.path));
        supplied.set(file.path, file);
    }
    const names = [], resources = [];
    let size = 0;
    for (const copy of selected) {
        check(copy && Object.getPrototypeOf(copy) === Object.prototype && Object.keys(copy).length === 5 &&
              copy.rule === "copy");
        const file = supplied.get(copy.path);
        check(file && file.target === copy.target);
        supplied.delete(copy.path);
        for (const key of [copy.target,copy.root,copy.path,copy.destination]) {
            check(typeof key === "string" && key.length && key.length <= 1024 &&
                  !key.includes("\0") && key.isWellFormed());
            names.push(key);
        }
        const n = decodedSize(file.data);
        size += n;
        if (size > 2097152) throw Error("Resources exceed 2 MiB in total");
        names.push(String(n));
        resources.push({package:selection.identity, target:copy.target, path:copy.destination, data:file.data});
    }
    const description = new TextEncoder().encode(names.join("\0"));
    check(description.length <= 524288);
    // Zero distinguishes a framed product from a plain version string.
    // Two little-endian lengths, ordinary request, copy names, then bytes.
    const packet = new Uint8Array(9 + main.length + description.length + size);
    const header = new DataView(packet.buffer);
    header.setUint32(1, main.length, true);
    header.setUint32(5, description.length, true);
    packet.set(main, 9);
    packet.set(description, 9 + main.length);
    let cursor = 9 + main.length + description.length;
    for (const resource of resources) {
        const raw = atob(resource.data);
        for (let i = 0; i < raw.length; i++) packet[cursor++] = raw.charCodeAt(i);
    }
    check(cursor === packet.length);
    return {packet, fuel, mode:-6, resources};
}

function readSelection(bytes) {
    const fields = new TextDecoder("utf-8", {fatal:true}).decode(bytes).split("\0");
    let i = 0;
    function next() {
        if (!fields[i]) throw Error("Incomplete product description");
        return fields[i++];
    }
    function list(max, read = next) {
        const n = Number(next());
        if (!Number.isInteger(n) || n < 0 || n > max) throw Error("Invalid product description");
        return Array.from({length:n}, () => read());
    }
    const version = Number(next()), identity = next(), product = next(), output = next();
    const targets = list(8, () => ({name:next(), dependencies:list(7), paths:list(64)}));
    const result = {version, identity, product, output, targets};
    if (fields[i] === "roots") {
        i++;
        result.roots = list(8);
        if (result.roots.length < 2 || output !== "library") throw Error("Invalid product root list");
    }
    if (i < fields.length && !["unassigned","unclaimed","copies"].includes(fields[i])) {
        result.platforms = list(2, () => ({name:next(), version:next()}));
    }
    if (fields[i] === "unassigned") {
        i++;
        result.unassignedPaths = list(64);
        if (!result.unassignedPaths.length) throw Error("Empty unassigned path list");
    }
    if (fields[i] === "unclaimed") {
        i++;
        result.unclaimedPaths = list(1024);
        if (!result.unclaimedPaths.length) throw Error("Empty unclaimed path list");
    }
    if (fields[i] === "copies") {
        i++;
        result.resources = list(128, () => ({
            target:next(), rule:"copy", root:next(), path:next(), destination:next()
        }));
        if (!result.resources.length) throw Error("Empty copied resource list");
    }
    if (version !== 1 || !targets.length || i !== fields.length) throw Error("Invalid product description");
    return result;
}

self.onmessage = ({data}) => {
    const {id, source, project, packageOptions, entry, modifiers, floatBatch = false, fuelPerCall = false,
           liveView = false, sharedView = false, fuel: sourceFuel} = typeof data === "string" ? {source: data} : data;
    let fuel = sourceFuel === undefined ? 1000000 : sourceFuel;
    let packet, resources, mode = -4;
    if (Object.hasOwn(data, "productRequest")) {
        try {
            if (Object.keys(data).some(key => key !== "id" && key !== "productRequest"))
                throw Error("Expected a standalone product request");
            ({packet, mode, fuel, resources} = productPacket(data.productRequest));
        } catch (error) {
            self.postMessage({id, diagnostic:error.message});
            return;
        }
    } else if (project !== undefined || packageOptions !== undefined) {
        try {
            if (source !== undefined || sharedView || liveView || floatBatch || fuelPerCall ||
                entry != null || modifiers != null || sourceFuel !== undefined)
                throw Error("Expected a standalone package");
            if (!packageOptions || Object.getPrototypeOf(packageOptions) !== Object.prototype ||
                Object.keys(packageOptions).some(k => k !== "fuel" && k !== "typeChecking"))
                throw Error("Unknown package compilation option");
            const {typeChecking = "explicit"} = packageOptions;
            if (typeChecking !== "explicit" && typeChecking !== "fast")
                throw Error("Expected explicit or fast type checking");
            if (packageOptions.fuel !== undefined) fuel = packageOptions.fuel;
            packet = encodePackage(project, typeChecking);
        } catch (error) {
            self.postMessage({id, diagnostic: error.message});
            return;
        }
    }
    if ((!packet && typeof source !== "string") || !Number.isInteger(fuel) || fuel < 0 || fuel > 0xffffffff) {
        self.postMessage({id, diagnostic: "Expected Swift source text and a UInt32 fuel limit"});
        return;
    }
    if ((typeof sharedView !== "boolean" && sharedView !== 3) || (sharedView && (liveView || floatBatch || entry != null || modifiers != null))) {
        self.postMessage({id, diagnostic: "Expected a standalone shared view"});
        return;
    }
    if (typeof fuelPerCall !== "boolean" || (fuelPerCall && (floatBatch || liveView || sharedView || modifiers != null))) {
        self.postMessage({id, diagnostic: "Per-call fuel requires a standalone module"});
        return;
    }
    if (typeof liveView !== "boolean" || typeof floatBatch !== "boolean" ||
        (liveView && entry != null) || (floatBatch && entry == null)) {
        self.postMessage({id, diagnostic: "Expected a live view or a scalar entry contract"});
        return;
    }
    let contract = "";
    if (modifiers != null) {
        if (entry != null || liveView || !Array.isArray(modifiers) ||
            modifiers.some(x => typeof x !== "string" || !x || x.includes("\0"))) {
            self.postMessage({id, diagnostic: "Invalid Wasm modifier contract"});
            return;
        }
        contract = "\0\0" + modifiers.join("\0");
    }
    if (entry != null) {
        const fields = [entry.name, entry.result, ...(Array.isArray(entry.parameters) ? entry.parameters : [])];
        if (!Array.isArray(entry.parameters) || fields.some(x => typeof x !== "string" || !x || x.includes("\0"))) {
            self.postMessage({id, diagnostic: "Invalid Wasm entry contract"});
            return;
        }
        if (floatBatch) fields.unshift("");
        contract = fields.join("\0");
    }
    if (fuelPerCall) contract = "\0\0\0" + contract;
    try {
        const encoder = new TextEncoder();
        const input = packet ?? encoder.encode(source);
        const signature = encoder.encode(contract);
        const length = input.length + signature.length;
        if (length > 0x7fffffff) throw Error("compiler input too large");
        const ptr = runtime.ftls_alloc(length);
        bytes(ptr, length).set(input);
        bytes(ptr, length).set(signature, input.length);
        output = undefined;
        const status = runtime.ftls_compile(ptr, input.length, packet ? mode : sharedView === 3 ? -3 : sharedView ? -2 : liveView ? -1 : signature.length, fuel);
        if (!output) throw Error("compiler returned no result");
        if (mode === -6 && status < 0) self.postMessage({id, wasm:output, resources, commandStatusOffset:~status}, [output.buffer]);
        else if (status) self.postMessage({id, diagnostic:new TextDecoder().decode(output)});
        else if (mode === -5) self.postMessage({id, selection:readSelection(output)});
        else self.postMessage({id, wasm:output, resources}, [output.buffer]);
    } catch (error) { self.postMessage({fatal:String(error)}); }
};
boot().catch(error => self.postMessage({fatal:String(error)}));
