# Private SDK leaf experiment

This native-only experiment compiles the unchanged [client](Controls/Client.swift)
with FTLS. It links stock Swift Wasm code from the released CoreGraphics
archive. The Worker, Shaker and package selection do not use this path.
The SDK must match isomer_hermetic_toolchains isomer-6.4.2.12 and Swift
6.4.2. The symbol graph, stock compiler, archive utilities and digest
command are offline test and packaging tools. The compiler consumes
in-memory inputs and has no process or file dependency.

## Boundary

The partial index binds the SDK owner and revision, target, binary
module and archive digests, object target features, type layouts,
symbols, lowered signatures, parameter permutations and body digests.
The host supplies an independently trusted index digest and canonical
codec. The trial host precomputes digests before invoking FTLS. A
deployment would bind the digest to its trusted release manifest and
check available engine features.

* The build-time reader extracts strong definitions from the linking
  section. It marks bodies containing code relocations as ineligible.
  It supports only the section and relocation forms in this pin.
* The stock probes use unlabeled inputs in receiver-first order. The
  tool checks the Swift declaration, LLVM call permutation, Wasm
  assembly and object type. The compiler uses the resulting roles for
  any matching call. It has no CoreGraphics operations.
* The [Swift 6.4.2 LLVM caller](https://github.com/swiftlang/llvm-project/blob/swift-6.4.2-RELEASE/llvm/lib/Target/WebAssembly/WebAssemblyISelLowering.cpp#L1212-L1231)
  and [callee](https://github.com/swiftlang/llvm-project/blob/swift-6.4.2-RELEASE/llvm/lib/Target/WebAssembly/WebAssemblyISelLowering.cpp#L1430-L1442)
  add missing swiftself and swifterror operands independently. Both
  are unused in these probes. FTLS supplies zeros. Any used context,
  error parameter, Swift sret, ownership or runtime requirement is
  outside this trial.
* A client has one import and public synchronous functions returning
  one call with simple arguments. The supported values are contiguous
  records of doubles and direct Bool results. A multi-double IR return
  becomes a leading address on this Wasm target. Its offsets come from
  the LLVM aggregate. The guest uses one unexported page when needed.
  Every successful return must execute a single suffix of checked
  constant-offset stores. The leaf cannot read memory, loop or call
  out. Traps remain traps. The test harness exposes the result as
  multiple Wasm values.
* Activation stages code and validated bytes. A failed candidate keeps
  the previous guest and cache. A host that runs a guest must also
  validate it in its runtime before exposing it to a user. The test
  harness checks inclusion of the original bytes during staging and
  runs independent engines afterward.

## Reproduce on Linux

Use a fresh directory, the Swift 6.4.2 release tools on PATH, Bash,
shasum, WasmKit and the pinned wasm32-unknown-wasip1 SDK root in SDK.
Run from the FTLS root. No SDK products or binaries belong in Git.

```bash
set -euo pipefail
root=$PWD
tools=$root/Tools/SDKLeaves
sources=$root/Sources/FTLS
swift test -j 4 --filter sdkLeaf
host=$(swift build --show-bin-path)
work=$(mktemp -d)
cd "$work"
mkdir declarations
lib=$SDK/swift.xctoolchain/usr/lib
common=(-target wasm32-unknown-wasip1 -sdk "$SDK/WASI.sdk"
  -resource-dir "$lib/swift_static" -Xcc -D_WASI_EMULATED_SIGNAL
  -module-cache-path "$work/modules")
swift-symbolgraph-extract "${common[@]}" -module-name CoreGraphics \
  -minimum-access-level public -output-dir declarations
stock=(swiftc -j1 -swift-version 6 "${common[@]}" -static-stdlib
  -Osize -whole-module-optimization)
client=("${stock[@]}" -parse-as-library -module-name LeafClient
  "$tools/Controls/Client.swift")
"${client[@]}" -emit-ir -o leaf.ll
"${client[@]}" -emit-assembly -o leaf.s
link=(-Xclang-linker "-resource-dir=$lib/clang" -Xlinker -lwasi-emulated-signal
  -Xlinker --strip-all)
"${stock[@]}" -module-name Controls "$tools"/Controls/{Client,main}.swift \
  "${link[@]}" -o Controls.wasm
wasmkit run Controls.wasm > stock.txt

swiftc -swift-version 6 -j1 "$sources"/SDKLeaf{Index,Check}.swift \
  "$tools"/{Object,Describe}.swift -o describe
./describe "$lib/swift_static/wasi" selected
gzip -6nc selected/index.json | wc -c
swiftc -swift-version 6 -j1 -use-ld=lld -I "$host" -L "$host" \
  -lFTLS -lFTLSCore "$tools/Trial/main.swift" -o trial
./trial selected "$tools/Controls/Client.swift" \
  c4982255a7a599498d3c0e193ef777e83d739aa76d45dc98bf8b69e8373669b3

"${stock[@]}" -module-name Controls Edited.swift "$tools/Controls/main.swift" \
  "${link[@]}" -o EditedStock.wasm
wasmkit run EditedStock.wasm > edited-stock.txt
```

The final directory contains two independent stock oracles and two
605-byte FTLS guests. To check all 484 rows in each against WasmKit,
build [Trial/Verify.swift](Trial/Verify.swift) against the host's
WasmKit module and run it in that directory. This optional runtime is
outside FTLS's dependency graph. The oracle records both Boolean
results and binary64 input and output bits. The edit exchanges the dx
and dy arguments. No compiler or linker is shipped by this test.
