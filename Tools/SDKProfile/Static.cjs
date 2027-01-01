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
    function checkHooks(b, out) {
        const n = b.liveBlocks()
        const alloc = b.__wrap_malloc, free = b.__wrap_free, resize = b.__wrap_realloc
        free(0)
        const first = resize(0, 32), guard = alloc(128)
        require(first && guard && resize(first, 24) === first, "resize in place")
        require(!resize(first, -1) && b.liveBlocks() === n + 2, "failed resize")
        const moved = resize(first, 4096)
        require(moved && first !== moved && b.liveBlocks() === n + 2, "moving resize")
        const minimum = resize(moved, 0)
        require(minimum && b.liveBlocks() === n + 2, "zero resize")
        free(minimum)
        free(guard)
        b.__wrap___libc_free(b.__wrap___libc_malloc(32))
        free(b.__wrap___libc_calloc(2, 8))
        free(b.__wrap_calloc(4, 4))
        free(b.__wrap_aligned_alloc(16, 64))
        require(b.__wrap_posix_memalign(out, 3, 32) !== 0 && b.liveBlocks() === n, "invalid alignment")
        require(!b.__wrap_posix_memalign(out, 16, 32) && b.liveBlocks() === n + 1, "aligned block")
        free(new DataView(b.memory.buffer).getUint32(out, true))
        require(b.liveBlocks() === n, "allocation hooks")
    }

    // Observer format after the surface words and UTF-8 name is a sequence
    // of (finish byte count, UTF-8 bytes, Float bits) in application order.
    function layers(read, depth) {
        const bytes = read(0)
        require(bytes > 0 && bytes <= 256 && read(1) === depth, "material header")
        const words = Array.from({length: 11 + bytes}, (_, i) => read(i))
        for (let j = 0; j < depth; j++) {
            const count = read(words.length)
            require(count > 0 && count <= 64, "finish length")
            for (let k = 0; k < count + 2; k++) words.push(read(words.length))
        }
        return words
    }
    const bits = f => new Int32Array(new Float32Array([f]).buffer)[0]
    for (const name of ["Layer", "EditedLayer", "Coat"]) {
        const input = name === "Coat", plan = json(name + ".bindings")
        const oracle = await instantiate(name + ".stock.wasm")
        const expected = input ? [0, 1].map(long => [0, 1, 2].map(depth =>
            layers(i => oracle.control(long, depth, 0.53, 0.81, i), depth))) : layers(oracle.control, 1)
        const mod = await WebAssembly.compile(files[name + ".wasm"])
        const functions = [type.copy, type.take, type.destroy, type.method.symbol]
        const field = type.properties.find(p => p.name === "walnut")
        if (!input) functions.unshift(field.accessor)
        require(same(plan.functions, functions) && same(WebAssembly.Module.imports(mod).map(i => i.name),
            [profile.memory, ...functions]), "owned method bindings")
        const slot = i => plan.start + i * type.stride
        require(plan.start === profile.dataStart && plan.end === slot(input ? 4 : 3) &&
            plan.borrowedInput === (input ? slot(3) : undefined) && slot(6) <= plan.start + profile.dataBytes,
            "input overlaps owned storage")
        for (const counted of [false, true]) {
            const b = await instantiate(counted ? "ledger.wasm" : "build.wasm")
            const bytes = 2 * profile.dataBytes
            const allocation = (counted ? b.__wrap_malloc : b.malloc)(bytes)
            require(allocation && allocation <= plan.start && allocation + bytes >= plan.start + profile.dataBytes &&
                plan.memory === profile.memory && plan.tableStart === profile.tableStart &&
                b[profile.table].length === profile.tableStart, "slot reservation")
            if (counted) checkHooks(b, slot(4))
            const env = Object.create(null)
            for (const i of WebAssembly.Module.imports(mod)) env[i.name] = b[i.name]
            const c = (await WebAssembly.instantiate(mod, {env})).exports
            const run = c[plan.entry], dispose = c["ftls.dispose"]
            const destroy = b[type.destroy], copy = b[type.copy]
            function check(ptr, words) {
                const value = layers(i => b.inspect(ptr, i), words[1])
                require(same(value, words), "stock mismatch " + name)
            }
            const original = slot(4), survivor = slot(5), source = plan.borrowedInput
            function round(long, dropFirst) {
                if (!input) {
                    const result = run()
                    require(result === slot(2), "literal result")
                    check(result, expected)
                    dispose()
                    check(b[field.storage].value, results.Walnut)
                    return
                }
                const [zero, one, two] = expected[long]
                b.prepareInput(original, long)
                copy(source, original)
                const first = run(bits(0.53))
                require(first === slot(2), "first result")
                check(source, zero)
                destroy(source)
                copy(survivor, first)
                if (dropFirst) {
                    dispose()
                    check(survivor, one)
                } else {
                    destroy(survivor)
                    check(first, one)
                    copy(survivor, first)
                    dispose()
                }
                copy(source, survivor)
                const second = run(bits(0.81))
                require(second === slot(2), "second result")
                check(source, one)
                destroy(source)
                check(original, zero)
                check(survivor, one)
                check(second, two)
                if (dropFirst) {
                    destroy(original)
                    destroy(survivor)
                    check(second, two)
                    dispose()
                } else {
                    dispose()
                    check(survivor, one)
                    destroy(survivor)
                    check(original, zero)
                    destroy(original)
                }
            }
            for (let i = 0; i < 4; i++) round(i & 1, i & 2)
            if (counted && input) {
                b.markBaseline()
                const blocks = b.liveBlocks(), objects = b.liveObjects()
                const balanced = () => b.liveBlocks() === blocks && b.liveObjects() === objects
                // Deliberately retain a single non-inline String without layers.
                b.prepareInput(original, 1)
                require(!balanced() && b.liveBlocks() === blocks + 1 &&
                    b.liveObjects() === objects + 1, "missed retained object")
                destroy(original)
                require(balanced(), "control failed to recover")
                const before = b.allocatedObjects(), total = b.allocatedBlocks()
                for (let i = 0; i < 1000; i++) {
                    round(i & 1, i & 2)
                    require(balanced(), "live allocation after round " + i)
                }
                require(b.allocatedObjects() >= before + 2000 && b.allocatedBlocks() >= total + 2000,
                    "missing allocations")
                results.counts = [blocks, objects, b.allocatedBlocks() - total, b.allocatedObjects() - before]
            }
            require(!b.refusal(), "runtime")
        }
        results[name] = expected
    }
    require(!same(results.Layer, results.EditedLayer) && same(results.Layer, results.Coat[0][1]), "literal edit")
    if (profile.generated) {
        const {values, entries} = profile.generated
        const tag = type => values.findIndex(v => v.name === type)
        const pick = (owner, name) => {
            const matches = entries.filter(e => e.owner === owner && e.name === name)
            require(matches.length === 1, owner + "." + name)
            return matches[0].symbol
        }
        for (const [name, reference] of [["NativeOak", "Oak"], ["ImportedSpruce", "ImportedSpruce"]]) {
            const expected = vector((await instantiate(reference + ".stock.wasm")).control)
            const b = await instantiate("build.wasm")
            const plan = json(name + ".bindings"), ptr = b.malloc(2 * profile.dataBytes)
            require(ptr && ptr <= profile.dataStart && ptr + profile.dataBytes >= profile.dataStart, "allocation")
            require(plan.functions[0] === pick("Material", name === "NativeOak" ? "oak" : "spruce") &&
                plan.functions[1] === "family_value" && plan.start === profile.dataStart &&
                plan.end === plan.start + type.stride, "property")
            const env = Object.create(null)
            for (const key of [plan.memory, ...plan.functions]) env[key] = b[key]
            const {instance} = await WebAssembly.instantiate(files[name + ".wasm"], {env})
            for (let i = 0; i < 2; i++) {
                const out = instance.exports.read()
                require(out === plan.start && same(vector(j => b.inspect(out, j)), expected), name)
                instance.exports["ftls.dispose"]()
            }
        }
        // Compare the generated enum and method adapters against the same
        // independent stock caller as the direct Swift ABI client.
        const b = await instantiate("ledger.wasm")
        const mem = b.__wrap_malloc(8192)
        require(mem && mem % 16 === 0, "test allocation")
        const value = (name, op, dst, src = dst) => b.family_value(tag(name), op, dst, src)
        for (const v of values) {
            require(same([0,1,2].map(op => value(v.name, op, mem)),
                [v.layout.size, v.layout.stride, v.layout.alignment]), v.name)
        }
        const args = words => new Uint32Array(b.memory.buffer, mem, 12).set(words)
        const src = mem + 64, finish = mem + 256, number = mem + 320, out = mem + 512
        const copy = mem + 1024, moved = mem + 1536, chair = mem + 2048, node = mem + 3072
        const shape = entries.find(e => e.receiver === "Chair" && e.name === "positioned")
        function run() {
            b[pick("Material", "walnut")](src, mem, 0, 0, 0)
            b[pick("Material.Finish", "varnish")](finish, mem, 0, 0, 0)
            new DataView(b.memory.buffer).setFloat32(number, 0.53, true)
            args([src, finish, number])
            b[pick("Material", "applying")](out, mem, 3, 0, 0)
            value("Material", 3, copy, out)
            value("Material", 4, moved, copy)
            value("Material", 5, out)
            require(same(layers(j => b.inspect(moved, j), 1), results.Layer), "generated method")
            args([0, moved])
            b[pick("Chair", "init")](chair, mem, 2, 0, 0) // omit timber
            value("Material", 5, moved)
            new Float32Array(b.memory.buffer, number, 4).set([0.5, -1, 2, 0])
            args([chair, number])
            b[shape.symbol](node, mem, 1, 0, 0)
            value("Chair", 5, chair)
            value("Node", 5, node)
            value("Material.Finish", 5, finish)
            value("Material", 5, src)
        }
        run()
        b.markBaseline()
        const live = [b.liveBlocks(), b.liveObjects()]
        run()
        require(same([b.liveBlocks(), b.liveObjects()], live) && !b.refusal(), "generated allocation")
        results.Generated = [values.length, entries.length]
    }
    return results
}
