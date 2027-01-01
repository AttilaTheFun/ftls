// Runs in each isolated test worker. The counted twin observes calls
// inside the real swift_once implementation. It never supplies a pin.
module.exports = async function staticValues(files) {
    const json = name => JSON.parse(new TextDecoder().decode(files[name]))
    const profile = json("profile.json"), type = profile.owned
    const require = (ok, reason) => { if (!ok) throw Error(reason) }
    const instantiate = async file => {
        const mod = await WebAssembly.compile(files[file])
        require(!WebAssembly.Module.imports(mod).length, "unexpected imports")
        const b = (await WebAssembly.instantiate(mod, {})).exports
        b._initialize()
        require(b.seal(), "seal")
        return b
    }
    const vector = read => {
        const bytes = read(0)
        require(bytes > 0 && bytes <= 256 && read(1) === 0, "expected a named material without layers")
        return Array.from({length: 11 + bytes}, (_, i) => read(i))
    }
    const same = (a, b) => a.length === b.length && a.every((x, i) => x === b[i])
    const trap = f => {
        try { f() }
        catch (error) { if (error instanceof WebAssembly.RuntimeError) return; throw error }
        throw Error("invalid lifetime accepted")
    }
    const results = {}
    for (const name of ["Walnut", "Oak"]) {
        const oracle = await instantiate(name + ".stock.wasm")
        const expected = vector(oracle.control)
        const plan = json(name + ".bindings")
        const field = type.properties.find(p => p.accessor === plan.functions[0])
        require(field && field.module === profile.module && same(plan.functions,
            [field.accessor, type.copy, type.take, type.destroy]), "unexpected call sequence")
        const mod = await WebAssembly.compile(files[name + ".wasm"])
        const imports = WebAssembly.Module.imports(mod), exports = WebAssembly.Module.exports(mod)
        require(same(exports.map(e => e.name), [plan.entry, "ftls.dispose"]) &&
            exports.every(e => e.kind === "function"), "interface")
        require(same(imports.map(i => i.name), [profile.memory, ...plan.functions]) &&
            imports.every((v,i) => v.module === "env" && v.kind === (i ? "function" : "memory")), "bindings")

        // Installation always creates a new provider. Neither its memory
        // nor its disposal function is offered to another client.
        async function install(counted) {
            const b = await instantiate(counted ? "counted.wasm" : "build.wasm")
            const memory = b[profile.memory]
            // Only the instrumented twin adds the count callback to the table.
            require(b[profile.table].length === profile.tableStart + Number(counted) &&
                memory.buffer.byteLength === profile.pages * 65536 && profile.maximumPages <= 512, "layout")
            const meta = b[type.metadata].value, address = b[field.storage].value
            require(meta && address && meta !== b[type.descriptor].value &&
                address % type.alignment === 0 && address + type.size <= profile.dataStart, "identity")
            require(same([0,1,2,3].map(i => b.valueInfo(i)), [type.size,type.stride,type.alignment,meta]), "type")
            const bytes = 2 * profile.dataBytes, allocation = b.malloc(bytes)
            require(allocation && allocation <= profile.dataStart &&
                allocation + bytes >= profile.dataStart + profile.dataBytes &&
                plan.start === profile.dataStart && plan.end === plan.start + 2 * type.stride &&
                plan.end <= profile.dataStart + profile.dataBytes && plan.memory === profile.memory &&
                plan.tableStart === profile.tableStart, "reservation")
            const env = Object.create(null)
            for (const i of imports) env[i.name] = b[i.name]
            let state = "empty"
            if (counted) {
                require(!b.initialized() && !b.observed(), "eager initialization")
                const result = plan.start + type.stride
                env[field.accessor] = (context, error) => {
                    require(state === "empty", "outstanding result")
                    b.watch()
                    const ptr = b[field.accessor](context, error)
                    require(ptr === address, "static storage")
                    state = "borrowed"
                    return ptr
                }
                env[type.copy] = (dst, src) => {
                    require(state === "borrowed" && src === address && dst === plan.start, "copy")
                    b[type.copy](dst, src)
                    state = "temporary"
                }
                env[type.take] = (dst, src) => {
                    require(state === "temporary" && src === plan.start && dst === result, "take")
                    b[type.take](dst, src)
                    state = "live"
                }
                env[type.destroy] = ptr => {
                    require(state === "live" && ptr === result, "destroy")
                    b[type.destroy](ptr)
                    state = "empty"
                }
            }
            const client = (await WebAssembly.instantiate(mod, {env})).exports
            return {b, meta, address, read: client[plan.entry], drop: client["ftls.dispose"], state: () => state}
        }
        for (const counted of [false, true, true]) {
            const {b, meta, address, read, drop, state} = await install(counted)
            for (let i = 1; i <= 2; i++) {
                const ptr = read()
                if (counted) require(state() === "live", "uninitialized result")
                require(ptr === plan.start + type.stride && b.valueInfo(3) === meta, "result or metadata")
                const value = vector(j => b.inspect(ptr, j))
                require(same(value, expected), "stock mismatch " + name)
                drop()
                if (counted) require(state() === "empty", "undestroyed result")
                require(same(vector(j => b.inspect(address, j)), expected), "modified static")
                if (counted) require(b.observed() === i && b.initialized() === 1, "once")
                results[name] = value
            }
            require(!b.refusal(), "runtime")
        }
        // Each trap retires its instance, including any outstanding value.
        const overwrite = await install(false)
        overwrite.read()
        trap(overwrite.read)
        const duplicate = await install(false)
        duplicate.read()
        duplicate.drop()
        trap(duplicate.drop)
        trap((await install(false)).drop)
    }
    require(!same(results.Walnut, results.Oak), "edit did not change result")
    return results
}
