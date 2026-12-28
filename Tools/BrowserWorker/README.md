# Compiling Swift in a browser Worker

The Worker hosts FTLS itself as a Swift WASI reactor. It accepts ordinary
Swift source and returns Wasm bytes or a compiler diagnostic. Each edit
uses a fresh compiler. The app owns the running modules and state.

## Build and check

Use the matching Swift toolchain and WASI SDK with Node, Playwright Core
and Chromium. The SDK directory contains `swift-sdk.json`,
`swift.xctoolchain` and `WASI.sdk`. This check runs from the FTLS root.
Set `NODE_PATH` to the directory containing `playwright-core` and
`CHROMIUM` to the browser executable if needed.

```sh
swift Tools/BrowserWorker/Check.swift /path/to/wasm32-unknown-wasip1
```

Append `--stage /path/to/new-directory` to optimize the reactor for size,
strip it and copy the three runtime files into a new directory after
testing. Serve them together from the same origin. Only the build and
test need the host toolchain, Playwright and Node.

## Compile an edit

```js
import {FTLSCompiler} from "./compiler.js";

const compiler = new FTLSCompiler();
const entry = {
    name: "radiusV1",
    parameters: ["Float", "Float", "Float", "Float"],
    result: "Float",
};
const result = await compiler.compile(source, {entry, fuel: 4096});
if (result.wasm) {
    const candidate = await WebAssembly.compile(result.wasm);
    const {exports} = await WebAssembly.instantiate(candidate);
    console.log(exports.radiusV1(0.5, 2, 1, 1));
} else {
    console.log(result.diagnostic);
}
compiler.close();
```

Keep one compiler alive across edits. Requests may overlap and results
are routed to the caller. A fatal Worker error rejects outstanding
requests. A source diagnostic leaves the Worker available for repairs.
Only publish the latest requested version after validating a complete
evaluation. Retain the last successful module on errors or traps.

With no options, `compile(source)` accepts any supported Wasm program
and supplies 1,000,000 fuel units. The optional entry contract requires
a nonthrowing free function of the requested name and scalar types. It
rejects imports. Use a new export name when changing the contract.

The equivalent Swift API is available from the FTLS library.

```swift
import FTLS

let entry = WasmEntryPoint("radiusV1", parameters: [.float, .float, .float, .float], result: .float)
let compiler = Compiler(configuration: .init(wasmFuel: 4096), plugins: [entry])
let bytes = try compiler.compile(source, to: .wasm)
```

The Swift library and command line emit unmetered Wasm by default.
Use `--wasm-fuel 4096` on the command line for the same budget.
One private i32 counter covers the whole instance. Each function entry
and each visit to a loop header, including the final condition, spends
one unit. An attempt to spend from zero traps and the instance stays
exhausted. Instantiate the compiled module again to reset the budget.
Fuel bounds control flow. It does not bound compilation, stack depth,
memory consumption, host imports or wall time. Use separate host limits
for those resources.

## Verification scope

The check runs the four-input `Radius.swift` function on 513 samples
in Chromium and compares their Float bits with official Swift. It
tests replacement, a bad edit, signature mismatch, fuel exhaustion,
repeated traps and recovery. The browser never sends the edits to a
compiler service. The test uses trusted scalar input and covers no UI
state, app SDK or native code replacement.
