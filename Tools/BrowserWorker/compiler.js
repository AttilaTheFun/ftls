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

    compile(source, {entry, fuel, liveView} = {}) {
        return new Promise((resolve, reject) => {
            if (!this.#worker) throw Error("Compiler closed");
            const request = structuredClone({id: ++this.#next, source, entry, fuel, liveView});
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
