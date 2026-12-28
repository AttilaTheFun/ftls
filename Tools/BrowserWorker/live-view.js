// Decode the versioned operations emitted by Compiler.liveView. Use only
// with modules produced by a trusted compiler. No user memory is imported.
const operations = [
    "screen", "stateInt", "stack", "end", "text", "beginKey", "keyLiteral", "keyInt",
    "endKey", "font", "color", "button", "buttonStyle", "expandBoth", "inset", "navigationTitle",
];

export async function compileView(compiler, source, {fuel = 1000000} = {}) {
    const {wasm, diagnostic} = await compiler.compile(source, {liveView:true, fuel});
    if (diagnostic) throw new Error(diagnostic);
    const module = await WebAssembly.compile(wasm);
    const decoder = new TextDecoder("utf-8", {fatal:true, ignoreBOM:true});
    const chunk = new DataView(new ArrayBuffer(16));
    let commands, literal;
    const env = {
        ftls_view1_bytes(_, a, b, count) {
            chunk.setBigUint64(0, a, true);
            chunk.setBigUint64(8, b, true);
            literal.push(...new Uint8Array(chunk.buffer, 0, count));
        },
    };
    for (const name of operations) {
        env["ftls_view1_" + name] = (_, tag = 0, alignment = 0, sized = 0, size = 0) => {
            const text = literal.length ? decoder.decode(Uint8Array.from(literal)) : "";
            literal = [];
            commands.push({name, text, tag, alignment, spacing: sized ? size : null});
        };
    }

    // Refill the budget for each independent evaluation. State lives in
    // SwiftUI. Guest functions receive state as values and return new values.
    function instance() { return new WebAssembly.Instance(module, {env}).exports; }
    function body() {
        commands = [];
        literal = [];
        instance().ftls_body1(0);
        return commands;
    }
    const program = body();
    const [screen, state] = program;
    if (screen?.name !== "screen" || state?.name !== "stateInt") throw Error("Expected a v1 live view");
    const actions = new Set(program.filter(op => op.name === "button").map(op => op.tag));
    const identity = JSON.stringify([screen.text, state.text, "Int", screen.tag]);
    return {
        identity, initial: state.tag, byteLength: wasm.byteLength, body,
        action(slot, value) {
            if (!actions.has(slot)) throw Error("Unknown live action");
            if ((value | 0) !== value) throw Error("Expected a wasm32 Int");
            return instance()["ftls_action1_" + slot](value);
        },
    };
}
