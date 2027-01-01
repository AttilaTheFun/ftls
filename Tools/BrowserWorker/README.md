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
strip it and copy the four runtime files into a new directory after
testing. The compiler reactor has a 128 MiB linear memory maximum. This
does not cap Worker heap allocations or the generated module. Discard
the Worker on a fatal error and preserve the last good guest. Serve the files together from the same origin. Only the build and
test need the host toolchain, Playwright and Node.

### Reproducing a staged build

Pin the FTLS commit, Swift toolchain, WASI SDK and build flags together.
Keep the sorted source order and run each build in its own work
directory. For a Bazel action, use the same relative object names
as `Check.swift`. Compile the bridge separately using the same Swift
options as the other objects, plus `-enable-experimental-feature Extern`,
`-module-name ftls` and `-c "$root/Tools/BrowserWorker/Bridge.swift" -o Bridge.o`.
Link `Bridge.o FTLSCore.o FTLS.o`
in that order. Copy the four staged files to the declared outputs.

On Linux ARM64 with Swift 6.4.2, compiling and linking the bridge in
one invocation creates an object under a random temporary path. That
path affects the 16-byte Swift module hash in the reactor's data
segment. The hash survives `--strip-all`. An absolute output path
containing the build root has the same problem.

To check a build, stage from two clean checkout paths using the same
pinned inputs. Both runs execute the Worker tests before copying files.
Compare the complete outputs, including metadata.

```sh
for file in compiler.js worker.js live-view.js ftls.wasm; do
    cmp "$stage_a/$file" "$stage_b/$file" || exit 1
done
```

## Embedding and cancellation

Serve this dedicated Worker with a [Content Security Policy on the
worker.js response](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Content-Security-Policy#csp_in_workers).
Restrict connections to its own origin. This policy permits the local
reactor fetch and [Wasm compilation](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Content-Security-Policy/script-src#unsafe_webassembly_execution).

```http
Content-Security-Policy: default-src 'none'; connect-src 'self'; script-src 'self' 'wasm-unsafe-eval'
```

The page should restrict `worker-src` to its own origin too. Keep
worker.js and ftls.wasm on that origin. Review the JavaScript host
and the endpoints there. Same-origin access includes those endpoints.

Guest fuel limits execution of generated code. A compile can occupy
the Worker until it finishes. To stop it, call `compiler.close()`
from the host. That terminates the Worker and rejects every pending
request. Keep the current guest and state outside the compiler.
Advance the edit revision, create a new `FTLSCompiler` and submit
only the latest authorized inputs. Measure both initialization and
the first useful reply on the actual device when choosing a deadline.

On the Swift 6.4.2 stage of `d73f0920` in Chromium 157, the first
uncached local Worker was ready in 61.1 ms and drew Counter in
123.5 ms. Across ten cached restarts, the median was 54.75 ms to
ready and 105.9 ms to the first snapshot. The worst observations were
62.2 ms and 116.7 ms respectively. This was a four-CPU browser run on
a shared ARM64 Linux host serving gzip over localhost. See the
[restart procedure](../../Progress.md#restarting-the-browser-compiler).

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

## Reuse a standalone instance

For a player that retains state outside Wasm, request a fresh budget for
each exported call. This supports scalar functions and flattened record
arguments and results. An optional scalar entry contract still validates
the named export.

```js
const result = await compiler.compile(source, {fuel: 512, fuelPerCall: true});
if (result.diagnostic) throw new Error(result.diagnostic);
const module = await WebAssembly.compile(result.wasm);
if (WebAssembly.Module.imports(module).length) throw new Error("Unexpected import");
const instance = new WebAssembly.Instance(module);
```

The Swift configuration is `Configuration(wasmFuel: 512, wasmFuelPerCall: true)`.
Each host call resets the private counter before entering the original
function. Calls within the guest share that counter, including recursion.
The next host call gets a new budget even after a trap. No reset function,
memory or counter is exposed. This mode rejects imports, Float batches,
live views and modifier schemas. The default remains cumulative.

A frame with 100 calls can spend 100 budgets. Cap calls and output size,
validate the ABI and returned values, and publish only a complete frame.
Keep shared projects in a terminable Worker with host limits on input size,
compilation and execution. Fuel alone does not provide isolation.

## Batch an ordinary Swift function

Use the same [radius source](Radius.swift) in a stock Swift app and in
the live editor. The adapter adds a batch call without changing the
source or the original scalar export.

```js
import {FTLSCompiler, compileFloatBatch} from "./compiler.js";

const compiler = new FTLSCompiler();
const candidate = await compileFloatBatch(compiler, source, {
    name: "radiusV1", arity: 4, fuel: 4096,
});
const rows = Float32Array.of(0, 2, 1, 1, 0.5, 2, 1, 1, 1, 2, 1, 1);
const radii = candidate.evaluate(rows); // [2, 2.5, 1]
compiler.close();
```

In Swift, use `Configuration(wasmFuel: 4096, wasmFloatBatch: entry)`
with the entry above. Version 1 accepts a standalone nonthrowing
function taking 1 through 16 Floats and returning one Float.

* Write rows of little-endian Float32 parameters in declaration order
  at byte zero of the exported memory `ftls_io1`. Its size is fixed at
  two pages (131,072 bytes) per instance.
* Call `ftls_map1(count: i32) -> i32` once. Its return value is the
  byte offset of the consecutive Float32 results immediately after
  the inputs. Zero rows are valid. Negative counts and counts beyond
  `floor(32768 / (arity + 1))` trap before the first write.
* The adapter spends one unit of fuel on entry and one per loop
  header including the last. Including a leaf function with no loop,
  513 samples cost 1,028 units. Extra calls and loops consume more.
* Discard the entire candidate on failure. Raw memory can contain a
  partial result after a trap. The JavaScript helper instantiates the
  compiled module with fresh memory and fuel on each evaluation and
  returns a copy only on success. Validate application constraints
  such as finite, positive radii before replacing a mesh. Keep
  persistent state and undo history in the host.

## Specialize a chain of value-returning methods

A trusted host supplies a versioned interface. The edited function
remains ordinary Swift, including imports. The compiler accepts one
free function taking and returning the same receiver type. Its body
returns that argument or a chain of calls with labeled, numeric literal
arguments, plus Float expressions over declared inspector inputs. The host declares the visible methods, types and which
arguments have defaults. Missing imports, ambiguous methods, wrong
labels and out-of-range literals produce diagnostics.

```js
import {FTLSCompiler, compileModifiers} from "./compiler.js";

const compiler = new FTLSCompiler();
const schema = {
    version: 1, module: "Scene", receiver: "Model", entry: "finish",
    methods: [
        {module: "Materials", name: "metallic"},
        {module: "Physics", name: "physical", parameters: [
            {label: "mass", type: "Float"},
            {label: "friction", type: "Float", hasDefault: true},
        ]},
    ],
};
const candidate = await compileModifiers(compiler, `
    import Scene
    import Materials
    import Physics
    func finish(_ item: Model) -> Model {
        item.metallic().physical(mass: 100)
    }
`, schema);
console.log(candidate.operations);
compiler.close();
```

The Swift API is `WasmModifierInterface.compile(_:fuel:parser:)`.
For the original literal signature, both hosts compile the full chain
to a constant table. A single
`ftls_apply1() -> i64` call spends one fuel unit and copies the table
to offset zero of a fixed page exported as `ftls_ops1`. The high 32
bits of the return value are the host interface version, the low 32
bits are the operation count. Each operation is eight little-endian
words. The first word is the one-based index into the method table.
The second is a supplied-argument mask, bit zero for parameter zero.
The next six hold Float32 or signed wasm32 Int values by parameter
position. Unused words are zero. The host must bump its version
whenever it changes the interface, including ordering.

The JavaScript helper returns ordered `{module, name, arguments}`
records with defaults omitted. Apply them to one copy of the current
value, validate it and publish the newest successful edit as a single
undo step. Never install a candidate from a different schema version.
The guest has no host imports, pointers to the scene or per-method
dispatch. This is a specialization for literal chains, with at most
128 declared methods, six named parameters per method and 64 operations
subject to parser depth limits. It does not compile the host libraries
or general protocol witnesses or closures.

See [Finish.swift](Finish.swift) and [the Worker test](test.cjs) for
Shaker's real API. Set `FTLS_SHAKER_ROOT` to a Shaker checkout when
running Check.swift to also replay the Chromium operations against
the five Swift modules and compare the complete Node to stock Swift.
The optional reference requires a matching API, tested with b63af581.

### Inspector snapshots

List the additional Swift Float argument labels in declaration order.
Keep the same host interface and version for as long as this list and
the method table are unchanged.

```js
import {prepareModifiers} from "./compiler.js";

const program = await prepareModifiers(compiler, source, {
    ...schema, version: 2, floatInputs: ["weight"],
});
// Call again for every slider value without recompiling the source.
const change = program.evaluate({weight: 1.25});
```

For the schema in the example above, a matching function would be
`func finish(_ item: Model, weight: Float) -> Model { item.physical(mass: weight * 0.65) }`.
[FinishInputs.swift](FinishInputs.swift) shows the equivalent Shaker
program with two inputs. It compiles directly with stock Swift too.

The guest exports `ftls_apply2` taking up to 16 Float32 parameters
and returning the same packed version and count. Literal records are
initialized as before. The guest evaluates scalar expressions and
writes the computed Float arguments into their slots. The browser
reuses the compiled module and creates a fresh instance per snapshot.
Missing or nonfinite inputs, nonfinite results and traps leave the
previous version under host control. The receiver and arbitrary object
properties are unavailable inside guest expressions. Inputs work in
Float arguments. Int arguments still require literals.

### Selecting a chain at runtime

[FinishChoice.swift](FinishChoice.swift) uses ordinary Swift to choose
between oak and rusted steel. Compile once with the Shaker method list,
`entry: "weathered"` and `floatInputs: ["weight", "weathering"]`. Give
the entry its own interface version if replacing another contract.

```swift
public func weathered(_ node: Node, weight: Float, weathering: Float) -> Node {
    if weathering >= 0.5 && weight > 1 {
        node.steel().rusty(amount: weathering).physical(mass: weight * 0.65)
    } else {
        node.oak().physical(mass: weight)
    }
}
```

Both arms undergo checking. Each evaluation spends one fuel unit,
tests the predicate in Wasm, and materializes only the selected chain
in the existing output page. The returned count is authoritative even
when a previous evaluation wrote more records. An arm can return the
receiver unchanged. A ternary expression also works.

For longer chains, split the expression with immutable local bindings.
Each binding must use the preceding value. Include an explicit return
after the bindings, or return from both arms of a final `if`. The
compiler folds the shared prefix into each alternative. Each complete
path can contain up to 64 operations, with up to 64 bindings. Individual
expressions retain the parser depth limit. Nested choices, side effects,
mutable locals and arbitrary host calls are outside this adapter.

### Decoding in a Swift host

Use the same `WasmModifierInterface` to compile the source and decode
the result of a call made by your Wasm runtime. The runtime supplies the
64-bit return value and a stable view of the exported memory. The
decoder also accepts a copy of just the active prefix.

```swift
let commands = try bytes.withUnsafeBytes {
    try schema.decode(header: header, memory: $0)
}
for command in commands {
    if command.method.module == "Physics", command.method.name == "physical",
       case let .float(mass)? = command["mass"] {
        print(mass)
    }
}
```

Decoding validates the version, count, method indices, masks, required
arguments and finite Floats before returning any commands. Each command
owns six inline argument slots. The host applies domain checks, such as
positive mass, before committing a new scene. [NativeReference.swift](NativeReference.swift)
checks browser output against Swift using both full and shorter chains
in the same guest instance. The stock Shaker comparison runs separately
without linking FTLS.

## A SwiftUI screen

`Compiler.liveView(configuration:)` compiles one ordinary Swift source
file for wasm32. In the Worker, `compile(source, {liveView:true})` returns
the module. The optional adapter validates the first body and exposes
the commands and button actions to a SwiftUI host.

```js
import {FTLSCompiler} from "./compiler.js";
import {compileView} from "./live-view.js";

const compiler = new FTLSCompiler();
const view = await compileView(compiler, source);
const commands = view.body();
const button = commands.find(op => op.name === "button");
if (button) console.log(view.action(button.tag, view.initial));
compiler.close();
```

A host can keep its current state when a replacement's `identity`
matches in the same project. The key includes screen type, property
name, Int type and navigation context. Compile first, then install the
whole candidate between events. On a diagnostic, keep the previous
view. Each body or action instantiates the already compiled module
with a fresh fuel budget. An action trap leaves the caller's input
unchanged. Do not pass untrusted Wasm to this adapter.

The source can include an `@main` app with one WindowGroup and optional
NavigationStack. A single View declares one private `@State` Int with a
nonnegative literal initializer. The supported builder includes stacks,
Text with Int interpolation, Button with a single assignment, named
fonts and colors, button styles, default padding, a frame expanding in
both dimensions and a navigation title. The SwiftUI host supplies the
public APIs and reads the current value during interpolation. The guest
runs the action with checked wasm32 arithmetic. Arbitrary SwiftUI code,
general result builders and multiple state properties are outside v1.

The v1 Wasm guest exports `ftls_body1(context: i32)` and
`ftls_action1_N(value: i32) -> i32` for each button in source order.
Only the body calls synchronous `env.ftls_view1_*` imports. The adapter
collects text in UTF-8 chunks, then delivers an ordered array of
operations with name, text, tag, alignment and optional spacing. The
first two operations identify the screen and its initial state.
Action slots belong to a single compiled version. Never persist a slot
across a reorder.

## Shared screen v2

Use `compiler.compile(source, {sharedView:true, fuel:512})` or
`Compiler.sharedView(configuration: .init(wasmFuel: 512, wasmFuelPerCall: true))`.
The Worker refills fuel at each host call. Keep v1 for trusted previews.
The two interfaces are separate. V2 uses the same screen and view subset
with 1–32 private state properties initialized to nonnegative wasm32 Int
or Bool literals. Each Button assigns one property using its current value
and literals. Only Int interpolation is supported.

A shared guest has zero imports, no table or start function, and one
unshared memory with minimum and maximum one 64 KiB page. Verify the
sections, exact export types and resource limits before instantiation.
Allow only the memory export `memory`, `ftls_plan2() -> i32` and
`ftls_action2_N(i32) -> i32` for each button, starting at N = 0.
Require an active data segment at zero. Copy the returned byte count
from address zero after checking it is in 6...65536. Cap source,
module size, wall time and calls separately. A Wasm engine's validation
alone does not enforce the application contract.

The first four bytes are ASCII `FTV2`. A little-endian UInt16 count
of at most 1,024 records follows. Each record has a UInt8 opcode, a
UInt8 argument count, a little-endian UInt16 UTF-8 byte count, then
the arguments and the text. Each argument is a little-endian UInt64
except stack spacing, which is binary64. Check every length before
reading. Reject invalid UTF-8, trailing bytes, unknown operations,
wrong arity, unexpected text and nonfinite spacing. Require one screen,
then unique slots in declaration order, then one balanced root view.
Validate nesting, keys and modifier targets before publishing the plan.
Limit identifiers to 1...128 bytes and other text to 32,768 bytes.

| Code | Operation | Arguments in order | Text |
| ---: | --- | --- | --- |
| 0 | screen | navigation flag | Screen type |
| 1 | stateInt | initial value, 0...2147483647 | Property |
| 2 | stateBool | initial flag | Property |
| 3 | stack | horizontal flag, alignment, has spacing flag, spacing | |
| 4 | end | | |
| 5 | text | verbatim flag | Literal |
| 6 | beginKey | | |
| 7 | keyLiteral | | Literal |
| 8 | keyInt | Int slot index | |
| 9 | endKey | | |
| 10 | font | font index | |
| 11 | color | color index | |
| 12 | button | action index, target slot index | Title |
| 13 | buttonStyle | style index | |
| 14 | expandBoth | | |
| 15 | inset | | |
| 16 | navigationTitle | | Title |

Flags are 0 or 1. All indices are zero-based. Center alignment is 0.
The other alignments are top and bottom for horizontal stacks, leading
and trailing for vertical stacks. Font order is largeTitle, title,
title2, title3, headline, body, callout, subheadline, footnote, caption,
caption2. Color order is primary, secondary, red, orange, blue, green,
purple, pink. Styles are automatic, bordered and borderedProminent.

Check each slot reference and require consecutive action indices in
source order with at most 64 buttons. Pass the current value of the
target slot to its action and store the returned replacement in that
slot only. Use signed i32 for Int. Require 0 for false or 1 for true on
both sides of a Bool call. The result is the new value, including zero.
On a trap or an invalid result leave the prior state intact.

Within one project, match slots by screen type and property name.
A reorder or initializer edit preserves an existing value of the same
type. Initialize new names, drop removed names and reject a conflicting
type. Migrate a copy and publish it together with the new actions and
view between events. Discard stale events and keep the prior instance
on failure. The browser test includes a small host for its own fixture.
The application supplies its section verifier, renderer and storage.

## Guest-rendered screen v3

Use `compiler.compile(source, {sharedView:3, fuel:512})` to opt into the
[FTV3 contract](../../Documentation/SharedViews.md). Validate the guest
and its FTS3 schema before use. Populate its fixed state bank, call
`ftls_plan3()` and validate the returned byte span starting at 16384.
Each button references an action ID in the schema. The corresponding
`ftls_action3_N()` writes candidate values and returns their bit mask.
Only publish them together with a successful redraw. Check the minor
version before decoding. Filled shapes, backgrounds, title display mode
and default scroll anchor need 3.1, even in a conditional arm that is
currently hidden. A record array needs 3.2. Populate both banks and
the row count before rendering. Arrays remain read-only through
3.4. In 3.5 validate the selected candidate count and entire row
span after the action returns, including unused bytes, before a
private redraw. Retain the previous tree on any trap. CGSize state or an offset
requires 3.3. Zero unused height cells in both banks. Validate both
components and every offset as finite binary64 values in
−65536...65536. For a 3.4 GeometryReader, supply the viewport in
logical points, initially zero, at 8704 and 8712. Measure the outer
preview independently and coalesce resizes. The plan reuses the same
state on resize. Check the private validator signature in the
[function type table](../../Documentation/SharedViews.md#guest-function-types-by-minor-version).
A Bool? slot requires 3.6. Check the whole u64 cell in both banks
and the initial descriptor. Zero means nil, one means false and two
means true. Preserve these values by name and type when slots move.
Reject a switch to a plain Bool. Also require 3.6 for optional enum slots,
bounded Int sets and writes to size slots. Validate enum identity and
case order on reload. Check both set banks in signed order and the zero
tail, including after an insert that leaves the count unchanged. A size
write covers width and height together. An append or an indexed row
replacement requires 3.6. Read the entire candidate vector and count
as for a 3.5 replacement. Reject any unsupported use before install.
Every frame uses the schema’s minor version.

[Typed view helpers](../../Documentation/SharedViews.md#typed-helper-calls)
expand into ordinary snapshot records. Methods can receive the current
ForEach element and pass its fields to child views. The host needs no
new reader for composition. Use the operations and state actually
emitted to determine the required minor.

[Computed layout](../../Documentation/SharedViews.md#computed-layout)
uses the existing frame and offset records. The Wasm guest resolves
immutable dimensions on each redraw. Discard a failed plan and retain
the last validated frame, even if some records have already been written.

Keep using `sharedView:true` for FTV2. The two guest formats have
different exports.

## Resolved SwiftUI packages

Send the complete graph for one selected executable. Include exact source
text and project-relative paths. This example uses a Swift library for
the action and an App in the entry module.

```js
import {FTLSCompiler} from "./compiler.js";

const project = {
    version: 1, identity: "points", product: "Scoreboard", entry: "ScoreApp",
    modules: [
        {id: "library", moduleName: "Rules", kind: "library", dependencies: [],
         sources: [{path: "Sources/Rules/Score.swift",
                    source: "public func score(_ n: Int) -> Int { n + 1 }"}]},
        {id: "screen", moduleName: "ScoreApp", kind: "executable", dependencies: ["library"],
         sources: [
            {path: "Sources/ScoreApp/Entry.swift", source: `import SwiftUI
@main struct Entry: App {
    var body: some Scene { WindowGroup { Scoreboard() } }
}`},
            {path: "Sources/ScoreApp/Scoreboard.swift", source: `import SwiftUI
import Rules
struct Scoreboard: View {
    @State private var points = 0
    var body: some View {
        VStack {
            Text("Points")
            Button("Score") { points = score(points) }
        }
    }
}`},
         ]},
    ],
};
const compiler = new FTLSCompiler();
try {
    const result = await compiler.compilePackage(project, {typeChecking: "fast", fuel: 2048});
    if (result.diagnostic) throw Error(result.diagnostic);
    const guest = await WebAssembly.compile(result.wasm);
    console.log(WebAssembly.Module.exports(guest));
} finally {
    compiler.close();
}
```

`entry` names the Swift module. Each dependency names a module's `id`.
The host resolves the graph. The Worker never evaluates a manifest, reads
a source path or fetches a dependency. Optional `package` and file
`revision` fields are host metadata. Changes are determined from the
actual paths and UTF-8 contents. The Worker accepts up to 32 modules,
128 source files and 256 KiB for the encoded request. It rejects unknown
options, unsupported fields and malformed graphs.

Use `typeChecking: "explicit"` (default) or `"fast"`. Fuel defaults to
1,000,000 units per guest call. It bounds execution of generated code.
To cancel compilation, close the Worker and discard pending results.
One Worker keeps the last package session for edits. A checker, fuel,
module, dependency or path change creates a fresh session. A failed
compile returns a diagnostic. The host can continue using a previously
validated guest and its state.

The output uses the [snapshot protocol](../../Documentation/SharedViews.md).
An action can call an imported scalar function. An ordinary read-only root
can have zero state slots. Both cases emit a self-contained Wasm module.
Unsupported macros, resources, target settings and arbitrary SwiftUI
code still require a different build path.

## Verification scope

The check runs the four-input `Radius.swift` function on 513 samples
in Chromium and compares their Float bits with official Swift. It
tests replacement, a bad edit, signature mismatch, fuel exhaustion,
repeated traps and recovery. The browser never sends the edits to a
compiler service. A second test exercises
a live screen with two buttons, multibyte text, state identity, edits
and integer overflow. This Worker check needs no SwiftUI SDK. Rendering
and state persistence have separate application tests in Shaker.
