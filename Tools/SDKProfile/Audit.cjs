// Audit the pinned, unstripped test image. A changed libc or Swift runtime
// needs a new review of its allocation paths before using these counters.
const assert = require("node:assert/strict")
const {execFileSync} = require("node:child_process")

module.exports = function audit(bytes) {
    const mod = new WebAssembly.Module(bytes)
    assert.equal(WebAssembly.Module.imports(mod).length, 0)
    const b = new WebAssembly.Instance(mod).exports
    const expected = new Map([
        ["dlmalloc", ["malloc", "calloc", "realloc", "posix_memalign", "aligned_alloc", "internal_memalign"]],
        ["dlfree", ["free", "realloc.cold.1"]],
        ["internal_memalign", ["aligned_alloc", "posix_memalign"]],
        ["sbrk", ["dlmalloc"]]
    ])
    for (const name of ["malloc", "calloc", "realloc", "free", "aligned_alloc", "posix_memalign",
                        "swift_allocObject", "swift_bufferAllocate"]) expected.set(name, ["__wrap_" + name])

    // Zero imports makes each disassembled function ordinal its Wasm index.
    const records = execFileSync("bash", ["-eo", "pipefail", "-c",
        "llvm-objdump -d --no-show-raw-insn ledger.wasm | awk '" +
        "/^[[:xdigit:]]+ <.*>:$/ && $2 != \"<CODE>:\" { print \"F\", n++, $2 } " +
        "$2==\"call\" || $2==\"return_call\" { print \"C\", n-1, $3 }'"],
        {encoding: "utf8", maxBuffer: 64 << 20}).trim().split("\n")
    const names = [], calls = []
    for (const line of records) {
        const [kind, index, value] = line.split(" ")
        if (kind === "F") {
            assert.equal(+index, names.length)
            names.push(value.slice(1, -2))
        } else calls.push([+index, +value])
    }
    const raw = new Map()
    for (const name of expected.keys()) {
        const index = names.indexOf(name)
        assert.ok(index >= 0 && index === names.lastIndexOf(name), name)
        raw.set(index, new Set())
    }
    for (const [from, to] of calls) {
        assert.ok(names[from] && names[to])
        raw.get(to)?.add(names[from])
    }
    for (const [index, callers] of raw) assert.deepEqual(callers, new Set(expected.get(names[index])), names[index])
    // Node exposes the numeric Wasm index on these functions. Confirm it
    // against a known export before inspecting indirect call targets.
    assert.equal(names[+b.__wrap_malloc.name], "__wrap_malloc")
    function check(f) {
        if (typeof f === "function") assert.ok(names[+f.name] && !raw.has(+f.name), f.name)
    }
    for (const f of Object.values(b)) check(f)
    const table = b.__indirect_function_table
    for (let i = 0; i < table.length; i++) check(table.get(i))
}
