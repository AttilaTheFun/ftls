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

self.onmessage = ({data: source}) => {
    try {
        const input = new TextEncoder().encode(source);
        const ptr = runtime.ftls_alloc(input.length);
        bytes(ptr, input.length).set(input);
        output = undefined;
        const status = runtime.ftls_compile(ptr, input.length);
        if (!output) throw Error("compiler returned no result");
        if (status) self.postMessage({diagnostic:new TextDecoder().decode(output)});
        else self.postMessage({wasm:output}, [output.buffer]);
    } catch (error) { self.postMessage({fatal:String(error)}); }
};
boot().catch(error => self.postMessage({fatal:String(error)}));
