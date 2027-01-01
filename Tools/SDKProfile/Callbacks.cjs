// Run in disposable Node and Chromium workers. Only the fault probes
// intercept an adapter. Ordinary SDK calls stay entirely inside Wasm.
module.exports = async function callbacks(files, cancel) {
    const json = name => JSON.parse(new TextDecoder().decode(files[name]))
    const p = json("profile.json"), type = p.owned
    const require = (ok, message) => { if (!ok) throw Error(message) }
    const trap = f => {
        try { f() }
        catch (error) { if (error instanceof WebAssembly.RuntimeError) return; throw error }
        throw Error("missing callback trap")
    }
    const modules = new Map()
    for (const file of Object.keys(files)) {
        if (file.endsWith(".wasm")) modules.set(file, await WebAssembly.compile(files[file]))
    }
    function base(file) {
        const m = modules.get(file)
        require(!WebAssembly.Module.imports(m).length, "unexpected provider import")
        const b = new WebAssembly.Instance(m).exports
        b._initialize()
        require(b.seal(), "seal")
        return b
    }
    function install(name, ledger = false, observe) {
        const b = base(ledger ? "ledger.wasm" : "build.wasm")
        const plan = json(name + ".bindings"), mod = modules.get(name + ".wasm")
        const table = b[p.table], first = plan.tableStart, count = plan.tableEnd - first
        require(plan.memory === p.memory && table.length === first && first === p.tableStart &&
            count > 0 && count <= 8 && b.probe_stride() === p.callbacks.resultStride &&
            b.memory.buffer.byteLength === p.pages * 65536, "table or result layout")
        const scene = ["Original", "Moved", "Restored"].includes(name)
        const address = (ledger ? b.__wrap_malloc : b.malloc)(2 * p.dataBytes)
        require(address && address <= p.dataStart && address + p.dataBytes >= p.dataStart &&
            plan.start === p.dataStart && (scene ? plan.borrowedInput === undefined : plan.borrowedInput === plan.start) &&
            plan.end + 16 <= p.dataStart + p.dataBytes, "reservation")
        const bindings = [p.memory, p.table, ...plan.functions], env = Object.create(null)
        const imports = WebAssembly.Module.imports(mod)
        require(imports.length === bindings.length, "import count")
        for (const [i, imp] of imports.entries()) {
            require(imp.module === "env" && imp.name === bindings[i] &&
                imp.kind === (i === 0 ? "memory" : i === 1 ? "table" : "function"), "binding")
            env[imp.name] = b[imp.name]
        }
        const host = {b, table, first, scratch: plan.end, input: plan.start}
        if (observe) observe(env, host)
        require(table.grow(count) === first, "table changed")
        for (let i = first; i < plan.tableEnd; i++) require(table.get(i) === null, "occupied")
        const c = new WebAssembly.Instance(mod, {env}).exports
        for (let i = first; i < plan.tableEnd; i++) require(table.get(i)?.length === 2, "callback")
        return {...host, run: c[plan.entry], drop: c["ftls.dispose"]}
    }

    const control = base("Callbacks.stock.wasm").control
    function words(read) {
        const count = read(-1, 0), result = [count]
        require(count >= 0 && count <= 2, "unexpected child count")
        for (let j = 0; j < count; j++) {
            const n = read(j, 0)
            require(n > 0 && n <= 256 && read(j, 1) === 0, "unexpected material")
            for (let i = 0; i < n + 11; i++) result.push(read(j, i))
        }
        return result
    }
    function check(b, ptr, expected) {
        const actual = words((j, i) => b.probe_read(ptr, j, i))
        require(actual.length === expected.length && actual.every((x, i) => x === expected[i]), "stock mismatch")
    }
    const result = {}
    for (const [kind, name] of ["Zero", "Once", "Twice", "Nested", "Limit"].entries()) {
        const expected = [0, 1].map(long =>
            words((j, i) => control(kind === 4 ? 1 : kind, long, j, i)))
        require(expected[0][0] === [0,1,2,2,1][kind], "stock count")
        for (const ledger of [false, true]) {
            const {b, run, drop, input} = install(name, ledger)
            function round(long) {
                b.prepareInput(input, long)
                const ptr = run()
                require(ptr === input + type.stride, "wrong output")
                b[type.destroy](input)
                check(b, ptr, expected[long])
                drop()
            }
            round(0)
            round(1)
            if (ledger) {
                b.markBaseline()
                const blocks = b.liveBlocks(), objects = b.liveObjects(), before = b.allocatedObjects()
                for (let i = 0; i < 1000; i++) {
                    round(i & 1)
                    require(b.liveBlocks() === blocks && b.liveObjects() === objects, "capture leaked " + name)
                }
                const created = b.allocatedObjects() - before
                require(created >= 500, "missed heap captures")
                result[name] = [blocks, objects, created]
            }
            require(!b.refusal(), "runtime")
        }
    }

    const idle = install("Once")
    trap(() => idle.table.get(idle.first)(idle.scratch, 8))

    // Keep the earlier frame live while a second one is on top. Calling
    // back into the earlier body pushes a third frame without overwriting
    // either existing capture. Its owned result needs independent cleanup.
    let outer, reentered = false
    const h = install("Nested", false, (env, {b, table, scratch}) => {
        env.probe_once = (out, slot, ticket) => {
            outer = {slot, ticket}
            b.probe_once(out, slot, ticket)
        }
        env.probe_twice = (out, slot, ticket) => {
            if (!reentered) {
                reentered = true
                table.get(outer.slot)(scratch, outer.ticket)
                check(b, scratch, words((j, i) => control(3, 1, j, i)))
                b.probe_drop(scratch)
            }
            b.probe_twice(out, slot, ticket)
        }
    })
    h.b.prepareInput(h.input, 1)
    check(h.b, h.run(), words((j, i) => control(3, 1, j, i)))
    require(reentered, "missing nested call")
    h.drop()
    h.b[type.destroy](h.input)
    trap(() => h.table.get(outer.slot)(h.scratch, outer.ticket))

    // Same slot, new call. A saved ticket must fail even during the next
    // invocation, when its old stack address has been reused.
    let stale
    const reused = install("Once", false, (env, {b, table, scratch}) => {
        env.probe_once = (out, slot, ticket) => {
            if (stale) table.get(slot)(scratch, stale)
            stale = ticket
            b.probe_once(out, slot, ticket)
        }
    })
    reused.b.prepareInput(reused.input, 1)
    reused.run()
    reused.drop()
    trap(reused.run)
    for (const name of ["Exhaust", "Limit", "Nested"]) {
        let reached = 0
        const bad = install(name, false, (env, {table, first, scratch, b}) => {
            if (name === "Exhaust") {
                env.probe_twice = (...args) => { reached++; b.probe_twice(...args) }
                env.probe_leaf = (...args) => { reached++; b.probe_leaf(...args) }
            }
            if (name === "Limit") {
                // Recursively reenter until pushing one frame past capacity.
                let root
                env.probe_once = (out, slot, ticket) => {
                    reached++
                    if (slot === first) root = ticket
                    table.get(first)(out, root)
                }
            } else if (name === "Nested") {
                env.probe_once = (out, slot, ticket) => table.get(slot + 1)(scratch, ticket)
            }
        })
        bad.b.prepareInput(bad.input, 1)
        trap(bad.run)
        if (name === "Limit") require(reached === 8, "wrong depth limit")
        // One initial call, then each allowed callback reaches one SDK call.
        if (name === "Exhaust") require(reached === 65, "wrong invocation limit")
    }

    // Test host only. Commit at an idle boundary after checking the result
    // in a new instance. Clear retired entries, never patch the live table.
    let current, revision = 0
    function candidate(name, kind) {
        const instance = install(name)
        instance.b.prepareInput(instance.input, 0)
        check(instance.b, instance.run(), words((j, i) => control(kind, 0, j, i)))
        instance.drop()
        instance.b[type.destroy](instance.input)
        return {instance, revision: ++revision}
    }
    function retire({table, first}) {
        for (let i = first; i < table.length; i++) table.set(i, null)
    }
    function publish(change) {
        if (change.revision !== revision) { retire(change.instance); return false }
        if (current) retire(current)
        current = change.instance
        return true
    }
    const original = candidate("Once", 1)
    require(publish(original), "initial client")
    const late = candidate("Nested", 3), edit = candidate("Twice", 2)
    require(publish(edit) && !publish(late) && current === edit.instance, "stale activation")
    for (const old of [original.instance, late.instance]) {
        require(old.table !== current.table && old.b.memory !== current.b.memory, "shared edit")
        for (let i = old.first; i < old.table.length; i++) require(old.table.get(i) === null, "retired slot")
    }
    current.b.prepareInput(current.input, 1)
    check(current.b, current.run(), words((j, i) => control(2, 1, j, i)))
    current.drop()
    current.b[type.destroy](current.input)

    if (p.abi === "swift-wasm-scene-v1") {
        const size = 1 << 20
        function read(b, address, buffer) {
            const n = b.sceneJSON(address, buffer, size)
            require(n > 0 && n <= size && !b.refusal(), "Scene round trip")
            return JSON.parse(new TextDecoder().decode(new Uint8Array(b.memory.buffer, buffer, n)))
        }
        function equal(a, b) {
            if (Object.is(a, b)) return true
            if (!a || !b || typeof a !== "object" || typeof b !== "object" ||
                Array.isArray(a) !== Array.isArray(b)) return false
            return Object.keys(a).length === Object.keys(b).length &&
                Object.keys(a).every(k => Object.hasOwn(b, k) && equal(a[k], b[k]))
        }
        function oracle(name, x) {
            const b = base(name + ".stock.wasm")
            const tree = read(b, 0, b.malloc(size))
            require(tree.roots.map(n => n.id).join(",") === "chair,lamp,floor,key" &&
                tree.roots[1].transform.position[0] === x, "unexpected stock scene")
            return tree
        }
        function count(node) { return 1 + node.children.reduce((n, c) => n + count(c), 0) }
        const original = oracle("Original", 0.42), moved = oracle("Moved", 0.74)
        const first = install("Original"), second = install("Moved")
        const inspect = (host, expected) => {
            const ptr = host.run()
            const buffer = host.b.malloc(size)
            require(buffer && equal(read(host.b, ptr, buffer), expected), "scene differs")
            host.b.free(buffer)
            host.drop()
        }
        inspect(first, original)
        require(first.table !== second.table && first.b.memory !== second.b.memory, "shared edit")
        inspect(second, moved)
        // Native validation rejected the invalid edit. Use the same live
        // instance again before activating a fresh restoration.
        inspect(second, moved)
        inspect(install("Restored"), original)
        trap(() => first.table.get(first.first)(first.scratch, 1))
        trap(() => second.drop())
        const ledger = install("Original", true)
        ledger.run()
        ledger.drop()
        const {b} = ledger, blocks = b.liveBlocks(), objects = b.liveObjects()
        b.markBaseline()
        for (let i = 0; i < 100; i++) {
            ledger.run()
            ledger.drop()
            require(b.liveBlocks() === blocks && b.liveObjects() === objects, "scene leaked")
        }
        result.scene = {nodes: original.roots.reduce((n, c) => n + count(c), 0), blocks, objects}
    }

    // Notify the parent only after entering a callback with a live capture.
    // It terminates the worker inside the non-returning Wasm loop.
    const last = install("Once", false, env => { env.probe_leaf = () => cancel(result) })
    last.b.prepareInput(last.input, 1)
    last.run()
    throw Error("cancellation probe returned")
}
