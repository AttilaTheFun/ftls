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
make Furniture's property visible. The trial rejects additional imports,
parameters, other expressions and unrecognized access conventions.

Build.swift generates three typed Swift operations from this recipe.
Copy initializes the first slot from the borrow, take moves that value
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

This checks ownership transitions for a single returned static value.
It does not measure live allocations, test a heap-backed name or exercise
mutation of the layers. Those require separate controls.
