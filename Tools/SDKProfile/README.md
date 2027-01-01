# Import two Swift calls from a prelinked Wasm base

This native experiment compiles [an ordinary Swift function](Samples/Initial.swift)
with FTLS. The resulting client calls an SDK initializer and method directly.
An [edit](Samples/Edited.swift) changes the sign of the angle.
A [second input](Samples/Raw.swift) accepts a quaternion as stored so the
comparison also covers non-unit values. No SDK implementation is copied
into a client. No Shaker app or compiler Worker uses this path.

## Trust boundary

Build.swift is an offline profile producer and stock oracle. It uses
the Shaker source revision and Swift 6.4.2 Isomer SDK archive digest
in that file. It compiles ShakerGeometry, ShakerMaterials, ShakerScene
and Furniture with Swift 6, links public definitions with the runtime
and caps memory at 32 MiB. Runtime.c supplies private WASI responses
for this test. It denies clock, filesystem, output and other ambient
access. During trusted initialization it enables deterministic hashing
and returns ENOSYS for libc's initial stack guard entropy request.
The host seals that phase before any client runs.

Declarations.json is a manually reviewed subset for this specific build.
Vector3 uses three Float values and a padding lane. Quaternion stores a
Vector3 and a Float, with size 20 and stride 32. Each SDK export accepts
an indirect result address, flattened Float arguments, then receiver
lanes for the method, followed by unused context and error arguments.
The host pins this convention and the layouts. Wasm signatures alone
cannot prove them. Other conventions, missing symbols and unsupported
source forms produce diagnostics. There is no general Swift ABI importer.

### Overload completeness

The producer uses swift-symbolgraph-extract on the one imported module.
For each supported name and receiver, the pinned index records the full
public overload count, the precise Swift identifiers and the argument
labels, including overloads without a lowering. The current graph lists
three Quaternion initializers and one rotate method. Only init(axis:radians:)
and rotate(_:) have ABI recipes.

FTLS checks that every counted member has a distinct identifier and a
known label list. Exactly one member may match the call's labels, and
its identifier must agree with the recipe selected by parameter types.
A missing family, partial list, competing same-label overload, default
argument, variadic or unknown label list causes a diagnostic at the call.
FTLS does not rank overloads. This trial covers top-level types in the
pinned module. Additional imports and application extensions are refused.

The offline producer reads the base's memory and table declarations to
choose the scratch range. It writes a sorted-key JSON index. The pin is
SHA-256 over five concatenated UTF-8 strings, each preceded by its unsigned
LEB128 byte length. In order these are target, Swift language mode, ABI
version, lowercase base SHA-256 and lowercase index SHA-256. A consuming
host must already trust that pin. Preparing and checking together below
tests a local build. Never let an imported project supply its own pin.

The compiler checks the pin, actual export types and layout bounds in
memory. The caller provides the digest, canonical codec and engine
validation. The only allowed client image is the compiler's exact output
for that request. Changing the binding list, ranges or any module byte
invalidates it. The client emits no table entries, descriptors, metadata,
start routine or data segments. Its scratch writes are indirect calls
into the pinned provider. No overlapping activations share an instance.

Check.cjs runs the trusted local fixture with an isolated Node thread
and a Chromium worker. It checks a fresh instance's allocation covers
the requested range, binds only the named functions and memory and
checks the memory cap. Entry lanes cross JS as integer bits. Every
component must match a separately compiled stock Wasm control. A
rejected source edit leaves the preceding bytes and result available.
Each test worker enters an endless Wasm loop at the end and the parent
terminates it. This tests cancellation of execution only.

## Reproduce on Linux

Use Swift 6.4.2 release tools on PATH, GNU tar, shasum, sha256sum, Node
and playwright-core with a matching Chromium. Supply a local Shaker
checkout containing the pinned revision in SHAKER and the local
isomer-6.4.2.12 wasm SDK archive in SDK_ARCHIVE. The script verifies
the archive before extraction. Set CHROMIUM to the executable and
NODE_PATH to the directory containing playwright-core. Run in Bash
from the FTLS root. The build uses a new directory outside the checkout.

```bash
set -euo pipefail
tools="$PWD/Tools/SDKProfile"
swift test -j 4 --filter sdkProfile
host=$(swift build --show-bin-path)
work=$(mktemp -d)
swift "$tools/Build.swift" "$SHAKER" "$SDK_ARCHIVE" "$work/fixture"
cd "$work/fixture"
swiftc -swift-version 6 -j1 -use-ld=lld -I "$host" -L "$host" \
  -lFTLS -lFTLSCore "$tools/Trial/main.swift" -o trial
pin=$(./trial prepare "$tools")
./trial check "$tools" "$pin"
node "$tools/Check.cjs" "$pin"
```

The check covers 166 input rows per client, including both zero signs,
infinities, subnormals and multiple NaN representations. The real
inputs use 340, 341 and 208 client bytes on the tested build. These
exclude the base, index, compiler and host. The comparison establishes
no overall download saving or application coverage increase.

## Read an owned value from a Swift static

The second profile compiles [Walnut.swift](Samples/Walnut.swift) and
[Oak.swift](Samples/Oak.swift). Each returns a `Material` containing a
Swift String and an Array. The client calls the SDK's addressor with
two unused i32 lanes and receives an immutable borrow. The SDK owns
the once token, storage, metadata, descriptor and witnesses. The client
never imports the storage or computes offsets into the Swift value.

[Static.json](Static.json) describes one reviewed type and its static
properties. The producer checks the public graph for a unique declaration,
the precise property and result type IDs and a plain `static let`.
The Furniture extension graph supplies the diagnostic for
[Flax.swift](Samples/Flax.swift). Importing ShakerMaterials alone cannot
make Furniture's property visible. The trial rejects additional imports and
unrecognized access conventions.

Build.swift generates three typed Swift operations from this recipe.
For a static read, copy initializes the first slot. Take moves that value
into the second slot, and destroy ends the second slot's lifetime.
Only the second slot is live on return. Both slots use the pinned stride
and alignment. The exported entry returns its result address to a trusted
host for synchronous observation. The host must call `ftls.dispose()`
exactly once before another read. An instance-local state flag rejects
reentry, a second read before disposal and disposal without a live value.
On a trap or cancellation discard the instance. Keep one client per
instance and never carry result addresses across reloads.

### Checking initialization

In Node and Chromium the same client runs against the pinned base and
an independently linked test copy. [Once.c](Once.c) wraps `swift_once`
in that copy only. The wrapper forwards the original token to the real
runtime, counts entries into the initialization callback, and forwards
the original context. The callback adds one slot to the test table.
Two reads must use one token, callback, storage address and metadata
identity with exactly one initialization. A fresh instance starts with
zero observed initializations. The test also checks the typed operations'
arguments and order, and compares UTF-8 names, empty layer counts and
nine sampled Surface components bit for bit with separately compiled
stock Swift. The observation code is included in the base size.

Use the prerequisites and working directory from the Linux instructions
above. The SwiftPM test build supplies the native libraries.

```bash
set -euo pipefail
tools="$PWD/Tools/SDKProfile"
swift test -j 4 --filter sdkStatic
host=$(swift build --show-bin-path)
work=$(mktemp -d)
swift "$tools/Build.swift" "$SHAKER" "$SDK_ARCHIVE" "$work/fixture" --static
cd "$work/fixture"
swiftc -swift-version 6 -j1 -use-ld=lld -I "$host" -L "$host" \
  -lFTLS -lFTLSCore "$tools/Trial/main.swift" -o trial
pin=$(./trial prepare-static "$tools")
./trial check "$tools" "$pin"
node "$tools/Check.cjs" "$pin"
```

### Applying a finish to a copy

The `swift-wasm-owned-v2` profile adds one reviewed instance method.
[Layer.swift](Samples/Layer.swift) uses the walnut expression from
Console.swift. [EditedLayer.swift](Samples/EditedLayer.swift) changes
the amount from 0.53 to 0.81. [Coat.swift](Samples/Coat.swift) accepts
a Material and a Float. Only the indexed case, method and argument
label are available. The producer requires a single matching method
name in the pinned graph and checks the method, enum, case and type
identities. The case tag and call convention come from review of the
stock caller for this build. A new SDK requires a fresh review.

The host initializes the optional fourth slot with a typed copy before
each call and destroys it afterwards. This address is part of the
validated client. The client cannot pick an input pointer at runtime.
A Float input crosses the entry as i32 bits. The client copies the
borrowed value into slot one, moves it into slot two and calls the SDK
with an indirect result in slot three, a case tag, an f32 amount, the
guaranteed receiver and an unused error lane. It destroys slot two
before returning. Only slot three is owned by the client on return.

The test keeps an original and copies with one and two layers. It
destroys a copy first, then reverses the order and reads the survivor
in each case. The same checks run with a long UTF-8 name. Both engines
compare the name bytes, ordered finish bytes, amount bits and all nine
sampled components with separately compiled stock calls.

[Allocations.c](Allocations.c) instruments a separate build of the same
Swift objects. [Audit.cjs](Audit.cjs) checks direct calls, table entries
and exports in the final image with llvm-objdump and Node 22. The ledger
tracks live libc blocks and tags the blocks returned by swift_allocObject
and swift_bufferAllocate. It traps on unknown frees, duplicate live
addresses, overflow or removal of a warm-up block. A held long name must
add exactly one block and one tagged object. Releasing it must restore
both counts. Each of 1,000 rounds must also restore both counts. This
test covers the pinned fixture's allocation paths. It cannot establish
ARC correctness for unrelated SDK code, runtime caches or shared clients.
The ledger and initializer counter stay out of the pinned image.

## Scoped SDK callbacks

Use the static trial commands above, substituting `--callbacks` for
`--static` and `prepare-callbacks` for `prepare-static`. The optional
profile includes a [test SDK](Samples/CallbackProbe.swift) and a
[Swift adapter](Samples/CallbackAdapter.swift). The pinned compiler
produces the graph, SIL and Wasm assembly. The FTLS driver starts at a
typed chain of calls. It does not parse SceneBuilder source yet.

### What can call back

The graph contains eight public functions in CallbackProbe. Three
have exactly one synchronous nonescaping `() -> [Node]` parameter.
The other five each receive one named refusal for `@escaping`,
`@autoclosure`, `@Sendable`, `async` or `throws`. Use the complete
declaration. The abbreviated parameter fragments omit the first two
attributes with Swift 6.4.2. Check both Node identities and reject a
second declaration under the same name. The trial validates the stock
noescape SIL and the indirect Wasm call signature. These checks cover
this test module only.

The once probe forwards the closure to the real Node initializer.
The other two invoke it zero or two times. A test leaf converts its
captured Material into one node. The adapter supplies the native Swift
closure and fresh uninitialized array storage for each invocation.
It calls the client indirectly with an output pointer and an i32
ticket, then moves the owned array out. A separate stock caller uses
ordinary Swift closures.

### Installation and lifetime

Validate the complete client against the pinned profile and current
reservation. Grow the fresh provider table by the exact number of
callbacks. Verify every added slot is null. The client imports this
table and installs a single active element segment at its old end.
No client initializer runs. Do not reuse instances across edits.

Each call pushes an aligned frame containing a unique ticket, a
callback ordinal and a typed copy of its input. A nested call copies
from its enclosing frame. A callback borrows its capture only while
its frame is active. Check the depth encoded in the ticket, the full
ticket and the ordinal before reading the value. Any active frame can
be addressed. Clear the ticket before destroying the copy and popping
the frame. The caller owns the original input and must dispose the
client's returned array once. The limits are eight nested frames,
256 bytes per frame and 64 callbacks per entry. A ticket never wraps.

[The test host](Callbacks.cjs) checks early and late delivery, reentry
into an outer frame, expired and mismatched tickets, reuse of a stack
address, depth and invocation limits, and allocation balance. Compare
the ordered results and material bytes against stock before publication.
At an idle boundary publish only the latest validated revision and clear
retired table slots. On a trap or cancellation discard the entire isolated
instance and all references. There is no guest unwinding guarantee. Both
test hosts terminate a worker in a loop reached with a live capture.

## Generate SDK families

Run the same commands as for the static profile with `--families`
and `prepare-families`. The 64 MiB provider limit still applies.
Generation uses the four pinned source modules and their complete
public symbol graphs, including extension graphs. The stock compiler
and linker are offline SDK build tools. Neither runs in FTLS.

[Generate/main.swift](Generate/main.swift) sorts the public declarations
and Model conformances before checking [Graph.sha256](Generate/Graph.sha256).
The digest covers refused declarations and synthesized projections too.
On a mismatch stop before generating Swift. Review the changed inventory,
including all overloads and default arguments, before changing the pin.
Each run tests this gate by adding an overload, changing a default and
introducing an effect. The compiler also checks the provider and full
packaged index against a separate host pin before binding any adapter.

The reviewed unit is a calling convention for a set of value types.
Families cover synchronous initializers, static lets, enum cases, concrete
methods, Model extension calls and a subset of SceneBuilder. Specialize
Model calls for concrete conformers from the graph. Limit buildBlock to
zero through eight arrays. The stock compiler supplies enum tags, default
expressions, witness calls and the Swift closure representation.
Unsupported declarations appear in `coverage.tsv`. The first applicable
refusal wins. Effect and ownership modifiers come from keyword and
attribute fragments. An identifier such as `asyncLoad` has no effect.

### Calling convention

Each generated call takes five i32 lanes. Supply an uninitialized result
address, an aligned vector of borrowed input addresses, a parameter
presence mask, an optional callback table index and its ticket. Slot zero
holds the receiver for methods. Other slots follow declaration order,
including gaps for omitted arguments. Bit zero represents the first
explicit parameter. A set bit on a supported optional input supplies a
nonoptional value for Swift promotion. An unset bit only selects a
declared default. Explicit nil inputs remain unsupported. Invalid masks
trap. For a supplied SceneBuilder callback use the scoped protocol above.
Clients must establish the correct types, bounds, alignment, lifetime and
visibility before emitting a call. Raw exports are for the trusted linker.

`family_value` takes a type index, an operation and two addresses.
Operations 0 through 2 query size, stride and alignment. The packager
reads them from the sealed provider. Operations 3 through 5 initialize
a copy, move a value and destroy a value. Keep the addresses disjoint for
copy and move. The generated typed Swift switch handles owned storage.

`families.json` is the intermediate binding list. The final `profile.json`
also includes measured layouts, earlier probe recipes and the provider
digest. `coverage.txt` gives direct declaration counts by module, counting
extensions in the declaring module. One declaration can produce several
adapters. Synthesized methods on conforming types are listed separately
and excluded from the direct count.

The native trial emits two property clients and refuses an unimported
Furniture extension. Node and Chromium compare the clients and a generated
finish application against stock Swift. They also exercise the default
timber argument of Chair, a Model extension call, layout queries and typed
copy, take and destroy. This establishes selected adapter behavior.
Admission alone does not imply Swift source resolution or test execution.

## Compile a Studio starter

Use the static profile commands with `--scene` and `prepare-scene`.
The offline build reads [ScriptExample.source](https://github.com/AttilaTheFun/shaker/blob/ddacb46de1261663fd4035785cbccd81aa079086/studio/App/SceneScript.swift#L8-L21)
from the pinned Git archive. Swift evaluates that literal in a temporary
file. Check the UTF-8 digest before compiling the starter and a second
revision with a different lamp position. Both compilers receive the same
bytes. Only the offline SDK build and independent controls use stock
Swift. The provider contains a test observer that encodes a borrowed
Scene and checks that decoding it returns an equal value.

The native FTLS trial accepts one parameterless synchronous function
returning a Scene with a single capture-free trailing builder. The host
grants modules independently of source imports. Resolve calls by visible
module, declaration kind, receiver, ordered labels and declared defaults.
Require one candidate before checking operand types. Select concrete
Model specializations, call buildExpression on each result in order,
then buildBlock once for up to eight expressions. Reject nested builders,
control flow and unknown or ambiguous calls. Plain UTF-8 literals are
limited to 1,024 bytes. The SDK initializes the actual String. Decimal
Float literals and three-element Vector3 literals use the pinned layouts.
An omitted optional retains its Swift default. The generated adapter
promotes a supplied wrapped value.

For this subset the closure context needs only a ticket. Allow one
active frame, no reentry, at most 64 invocations and 64 KiB total scratch.
Keep initializer and callback temporaries disjoint. Move the final owned
array into SDK output storage. Destroy arguments in reverse order and
retain the Scene until explicit disposal. The caller must discard the
instance after any trap. Each edit has its own memory and table.

The Node and Chromium checks compare all decoded fields, root order and
child order against stock, then reuse the edited instance on rejection
and restore the original bytes. The checks cover scene construction.
Renderer output and compiling this client inside a browser remain open.
The trial requires explicit imports even for some contextual members
that stock Swift finds transitively, including Material.walnut.

## Retained owner control

[RetainedOwnerTests.swift](../../Tests/FTLSTests/RetainedOwnerTests.swift)
is a stock Swift control for a stored, synchronous, throwing main-actor
callback with an owned array result. SwiftPM and Bazel run the native
test. To run the same checks offline in Node with Swift 6.4.2, use the
path to the SDK's wasm32-unknown-wasip1 directory and a new output path.

```sh
swift Tools/SDKProfile/Retained.swift "$sdk" "$output"
```

The regular reactor and its allocation-tracking twin must each have
zero imports. Both use the sealed runtime and a 32 MiB memory ceiling.
Only the twin uses the larger 1,024-block test ledger. After one warmup
the ledger protects every live block against release or reallocation.
Each repeat must allocate new Swift objects, then restore both counts.

The stock owner stores and copies a Swift closure. A weak slot table
tracks live boxes. A ticket identifies the guest, slot and a monotonically
increasing generation. Each invocation pins its box through the call.
Retired boxes still held by Swift consume capacity and throw before
dispatch. Exhausting the generation counter permanently refuses new
boxes. The signature check takes a concrete parameter type before
conversion. It refuses a nonthrowing parameter because retirement must
be observable. A nonthrowing expression can still supply a throwing
parameter. The test supplies the declaration type directly. Extracting
it from an SDK index remains open.

Limits are 64 live boxes, 256 bytes of inline capture layout per box
and eight distinct nested invocations. Heap backing counts against
guest memory. The probe passes immutable payloads to capture-free
operations. Its error object and lifetime witness test identity and
cleanup. They grant no compiler support for reference captures.

Keep exactly one code revision per guest. Discard the entire retired
guest instead of installing another revision into its table. The host
design allows at most one active guest and one candidate or draining
guest per project. At that bound discard the obsolete guest before
admitting another. Drain in-flight work before normal teardown.
Discard a trapped instance without calling guest destructors.
This test models admission closing and checks old tickets. Host
replacement during a draw, cancellation, traps, shared fuel, executor
delivery and code generation are separate work.
