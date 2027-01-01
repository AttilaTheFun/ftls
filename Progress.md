# Milestone 1 · Swift to WebAssembly

[Milestone PR #1](https://github.com/AttilaTheFun/ftls/pull/1) merged
on 2026-12-26 after Nimbus verification. The hosted PR check passed.

- [x] Shared SwiftPM and Bazel targets, library and swiftc executable
- [x] SwiftSyntax adapter, file-local AST, declaration index and Explicit checker
- [x] Typed stack IR, integer simplifications and direct Wasm emission
- [x] Incremental file and body caches, diagnostics, CLI and JSON lines server
- [x] Independent execution, differential tests and benchmark report
- [x] Embedding, language, architecture and roadmap documentation

## Evidence

The initial implementation was tested at 56f6f4e. On Nimbus Linux arm64
with Swift 6.4.2, SwiftPM and Bazel 9.1.1 passed `swift Tools/CI.swift`
in the Swift development image and the shared CI image. Each ran nine
Swift Testing groups, including 26 invalid programs, a 1,500-term expression
and session invalidation. Both build systems exercised the CLI, server,
Swift oracle and Node engine, with 5,248 integer cases per optimization
mode. The development lease also used WABT 1.0.34. A separate SwiftPM
consumer compiled a doubling function and a two-file edit. Node returned
42 and 43 respectively. See [measurements](Documentation/Benchmarks.md).

## Apple compatibility

The follow-up at 91779d0 removes the OS 26 dependency on InlineArray and
bounds flat operator chains before precedence folding. On a Nimbus macOS
VM with Xcode 27.2, SwiftPM and Bazel passed all ten test groups and their
CLI products generated identical Wasm bytes for the examples. A SwiftPM
cross-build of the FTLS library emitted an arm64 iOS 17 module. This
verified compilation only, without running on a device.

## Follow-up

Profile parser and tree conversion separately. Extend differential tests as
the subset expands. ARM64, application frameworks, full Swift ABI support
and self-hosting are [future milestones](Documentation/Architecture.md).

## Operator locations

Review identified a source mapping regression in per-expression folding.
Three of four new cases reproduced wrong locations before the fix. Restoring
the parent offset after each fold and rebasing the detached syntax corrected
line, column and UTF-8 offsets in all four. All 11 SwiftPM groups passed on
Linux with this change.

# Milestones 2A, 2B and 3

## Native parser

Implemented the streaming UTF-8 lexer, native precedence parser and bounded
arena reservation. SwiftSyntax is opt-in through Reference. The root SwiftPM
checkout contains only swift-argument-parser. On a Nimbus Linux arm64
lease, Tools/CI.swift passed SwiftPM and Bazel, the separate reference
suite, both driver checks, official Swift vs Node and all integer cases.
The release benchmark with FTLS optimization enabled reached a median 1.15 million generated lines/s
with a 2.23 ms edit. See Documentation/Benchmarks.md for measurements.

## Next steps

Implement a target-aware encoder and cache, Apple arm64 Mach-O emission,
native execution, then value types, overloads and the ThreeCore workload.

## ARM64 objects

Implemented C ABI scalar execution for macOS Mach-O and Linux ELF,
including register and stack arguments, frame management, relocations,
checked arithmetic, control flow and target-aware caching. Verified on
Nimbus Linux and macOS arm64. Both ran all 5,248 integer cases per mode
and the official Swift example comparison. The Mac passed Apple's linker
with fatal warnings. Linux passed Tools/CI.swift, SwiftPM and Bazel.
The release Mach-O benchmark and commands are in Documentation/Benchmarks.md.
Next are value semantics and the ThreeCore matrix workload.

## Fast inference and ARM64 follow-up

Added Fast forward inference for initialized local variables. Explicit remains
the default. Compared output with typed sources for all three targets and
exercised Fast through the JSON server. The native lexer now rejects unsupported
Unicode punctuation and embedded no-break space in identifiers. ARM64 clears
upper bits of Bool arguments, exercised from C with dirty register values.
Nimbus Linux arm64 passed Tools/CI.swift, including 18 test groups, five
reference groups, Bazel and both optimization modes on ARM64 and Node.

## Value types and ThreeCore

The native parser and the independent SwiftSyntax adapter now handle
fixed-layout structs, extensions, overloads, SIMD and the control flow needed
by Three's unmodified Matrix4.swift. The fixture includes vector and
quaternion code from Rotation.swift. Euler angles and slerp still need
additional language and math library support. The aggregate convention
is private to FTLS. The compiler still needs the host Swift toolchain to build.

On Nimbus Linux arm64, Tools/CI.swift passed SwiftPM (22 test groups),
the opt-in reference package (8 groups), Bazel, driver and server checks,
Node and linked ELF execution. Both optimization modes matched official
Swift across 3,537 ThreeCore results plus 129 value-semantics probes.
The scalar integer checks also passed. The first 100,000-transform loop
took about 2.8 ms on FTLS Linux ARM64 with default optimizations and 0.25 ms with Swift -O in a
single trial. Optimize redundant copies and packed arithmetic next.

Apple Silicon verification exposed a debug worker stack overflow at the
64-term boundary. Splitting expression dispatch and bounding combined
recursion fixed the reproducer. Both native and reference parser boundary
tests now pass on macOS and Linux. An Xcode 27.2 lease ran all 3,666 checks
in both optimization modes with zero observed error and passed the scalar
suite. The median of three optimized FTLS release compiler runs on 20,000 generated lines
was 16.57 ms for Mach-O. The macOS lease was released after verification.

## Review follow-up for value semantics

Official Swift on Nimbus Linux, with and without optimization, confirmed
that a custom equality implementation must be used through !=, optional
payloads and enclosing types. Comparing two optionals of a non-Equatable
payload fails type checking. Comparing one with nil remains legal.
Also confirmed that ordinary arguments are evaluated before inout accesses
and after value receivers. A let property on a replaceable parent needs a
snapshot. Added ten differential checks including nested mutating calls.
Both modes of the ARM64 Linux and Wasm programs matched all 3,676 results.

## Vector optimization

The compiler now inlines small leaf functions, removes redundant snapshots
and packs groups of four independent Float operations. Linux ARM64
disassembly shows four packed multiplies and three packed adds in the
transform loop. On Nimbus Linux, Tools/CI.swift passed with SwiftPM, Bazel
and the opt-in SwiftSyntax package. All 3,800 results agreed with official
Swift in Node and linked ELF programs with and without optimization.
The test workload shrank from 41,856 to 31,136 bytes for ELF and from
13,621 to 10,507 bytes for Wasm. A single 100,000-transform trial took
2.90 ms unoptimized, 0.57 ms optimized and 0.24 ms with Swift -O on ARM64.
The timing is a development observation on shared hardware.

On macOS Xcode 27.2, the review follow-up passed all 3,676 results.
With the optimizer and expanded probes, 23 test groups and all 3,800
results passed in both modes with zero observed error. The Mach-O object
shrank from 39,596 to 29,500 bytes. The median optimized FTLS 20,000-line build was
15.95 ms across three runs. The Mac lease was released.

## Function reuse and parallelism

On Nimbus Linux, 28 SwiftPM groups, 8 SwiftSyntax groups, Bazel tests and
the Node and native checks passed. Differential testing caught missing end
offsets on initializers and subscripts in the SwiftSyntax adapter during
development. Both parsers now track the closing brace for every function
kind. Scalar edits inside a file preserve unaffected bodies. On 20,000
generated lines, editing one function reused 4,999 of 5,000 bodies on Wasm
and ELF. Four concurrent tasks produced the same bytes as serial compilation
in all five release trials. Tests also compare Mach-O, exercise one and many
files and check deterministic diagnostics. Value module edits still require
rechecking the module and only their parsing is parallel.

## Native comparisons and direct Swift calls

The comparison harness now times new-process object builds, real-source
clean and incremental work and a verified million-iteration recurrence. The
Swift driver receives an output file map and a body edit after a timestamp
tick outside the timer. The test checks the edited object's content and
modification time. On Apple platforms URL resource values could return
stale sizes and dates across unlink and recreate. The harness now reads
fresh attributes on each sample.

Nimbus Linux verified the scalar Swift caller with both optimization
modes through SwiftPM and Bazel. An Xcode 27.2 run with the subsequent
Rotation change passed the same caller and the updated measurements.
This is a register-level interoperability probe. Swift mangling, resilient
data layout and runtime metadata are still open.

## Rotation and Swift caller checks

FTLS now handles the complete original Matrix4.swift and Rotation.swift at
Three 01938ed. Both were compared with the upstream checkout byte for byte.
This includes quaternion interpolation, six Euler orders, nested tag enums,
tuple results and destructuring, a nonescaping local function and Float
math imports. Unsupported features still include general module loading,
classes, collections and ARC. The smaller standalone fixture remains.

Nimbus Linux passed Tools/CI.swift with 31 test groups, 9 differential
parser groups, SwiftPM and Bazel. The 5,330 results include 1,530 checks of
Euler conversions and slerp. Both ELF runs agreed exactly with Swift.
Both Wasm runs in Node stayed within 8.95e-8 absolute error using host
math functions. The harness also links six scalar Swift calls directly
to FTLS with explicit symbol names in both optimization modes. It checks
a narrow register calling convention only. The official Swift Linux linker
warned about a writable executable segment on its own reference program.
The linked FTLS probe had separate executable and writable segments.

Xcode 27.2 on Nimbus passed 31 test groups, 9 parser differential groups
and 5,330 linked Mach-O comparisons per mode. Both FTLS modes agreed
exactly with Swift -Onone. The maximum deviation of Swift -O from -Onone
was 8.95e-8 or less. The full Mach-O object was 50,449 bytes unoptimized
and 38,169 optimized. The VM was released. The first 34-group test of
value-module caching, under development separately, also passed there.

## Reuse and cross-compiler results

Value edits now compare the declarations outside function bodies and the
runtime import list. The session replays earlier inline candidates and
invalidates transitive callers. Nimbus Linux Tools/CI.swift passed. The
ThreeCore subset reused 19/20 bodies and each edited output matched a clean
rebuild. FTLS Fast with optimization enabled took 0.798 ms clean and
0.273 ms edited.

The review follow-up added single-call loop snapshots, nested calls to
the same local function and delayed SIMD constants across a call. On
Nimbus Linux, SwiftPM and Bazel passed with 34 test groups and the
reference package passed 9 groups. Both optimization modes passed all
5,334 cases, including the optional vector loop. Native values matched
Swift -Onone exactly. Wasm stayed within 8.95e-8 absolute error.

[Benchmarks](Documentation/Benchmarks.md) includes five native build
trials per tool, seven serial phase samples, memory, output sizes and
validated execution on all seven compilers. FTLS Explicit with the default
optimizer compiled the 100,000-line numeric subset workload in 95.73 ms
serial and 45.80 ms on four tasks for Wasm, and 103.08 ms and 57.86 ms
respectively for ELF. A second lease ran paired build and runtime modes
including Clang -O2, Rust opt-level=3, Go defaults, Zig ReleaseFast,
Swift -O, FTLC -O3 and FTLS --no-optimize. FTLC -O0 and -O3 compile-only
output was confirmed to contain .ftlc.tu and no native text. The runtime
test uses FTLC's own linker. The disposable toolchain lease was released.

## Opt-in static validation

The library accepts read-only CompilerPlugin implementations. RangeProofs
checks contracts in line comments on the typed scalar IR. FTLS retains
the original runtime checks. Input bounds are assumptions and functions
without contracts have no proof obligation. The analyzer rejects loops,
recursive dependencies and unsupported types. See Documentation/Proofs.md
for the scope and the research on Rattle, Blood and Bend 2.

The follow-up rejects malformed directive prefixes and checks every
literal against its integer domain. The full Nimbus Linux suite passed
41 tests and 11 reference groups with CLI and server recovery, including
a misspelled claim beside a valid one.

Before the follow-up, Nimbus Linux passed 39 test groups, 10 reference parser groups and Bazel.
Both build systems verified ordinary Swift type checking, byte identity
with proofs disabled and server recovery after failed proofs. WABT and
Node ran the successful example. A linked ELF call also returned the
expected result at Int32.max. A change only to the declared range in
server mode exposed possible arithmetic overflow before code emission.

## Integrated Linux ARM64 linker

Compiler.link and CompilationSession.link resolve calls directly from
MachineFunction buffers. The CLI and server can also return freestanding
ELF executables. Slots are reused while boundaries stay stable, with a
full rebuild on layout changes. Native math imports, macOS signing and
linking to system libraries remain outside this path.

Nimbus Linux passed 43 test groups, 10 reference groups and the complete
SwiftPM and Bazel checks. Both verifiers executed linked images, including
recursion and server edits. A two-function image was 256 bytes, had
separate RX load and RW stack flags in readelf and exited with status 42.

## Deferred linking

FTLI stores a module's Linux ARM64 instructions and unresolved call sites.
The driver maps a trusted file for a later link. The library borrows its
buffer. SwiftPM, Bazel and differential suites passed on Linux, including
44 test groups, 10 parser groups, truncated and malformed inputs and
executable identity with a direct link. The 25,001-function map and link
took 0.253 ms median with only two call relocations. Each stable edit
rewrote one function. See Documentation/Linking.md for the limits and
raw observations. All active leases were released.

## Refresh only edited scalar declarations

The session retains the scalar index and Wasm declaration sections for
matching file layouts and signatures. Reparsed functions always receive
fresh syntax IDs. Added tests for signature and spelling changes, file
movement, opt-out parsers and failure recovery. Nimbus Linux passed the
complete SwiftPM and Bazel suites with 47 tests and 10 reference tests.
FTLS Explicit with default optimization took median 0.444 ms per Wasm
edit, 3.049 ms for ELF and 1.038 ms for a Linux executable on the
100,000-line numeric subset benchmark. Each matched a clean build.
See [IndexTrials.txt](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/IndexTrials.txt) for raw trials.

## Reviewed proof policies

The host can require a separate file of typed contracts before processing
inline directives. Missing or changed declarations, duplicate claims and
attempts to rely on an inline proof for a policy dependency fail the build.
The analysis can now exclude a single endpoint on a failed equality check.
Nimbus Linux passed the full suite with 50 tests and 10 parser tests,
including exhaustive Swift Int8 operand comparisons for 100 range and
arithmetic combinations, diagnostics after edits, SwiftPM and Bazel,
CLI proof enforcement and execution on both backends.

## Ray, Vertex and range iteration

The new geometry fixtures use original Three Ray and Vertex declarations
and the bounds method with a smaller receiver and its private modifier
removed. FTLS supports half-open integer loops and lazy nil coalescing.
SwiftSyntax differential tests caught a prefix precedence regression.
Prefix parsing now binds above every infix operator.

Nimbus Linux passed 51 SwiftPM tests and 10 reference tests, Bazel and
5,598 comparisons per target and optimization mode, including parallel
and oblique rays, empty ranges, changing bounds and a trapping fallback
that must remain unevaluated. Native output matched Swift -Onone exactly.
The full class-based Raycaster and array-backed geometry remain unsupported.

## Conditional assignments and immediate arithmetic

Short scalar assignments composed of reads, literals and wrapping integer
arithmetic can use Wasm select and ARM64 CSEL. ARM64 also uses ADD/SUB
immediates and ADD with a shifted operand where wrapping semantics permit.
The checked path remains conditional.

On Nimbus Linux SwiftPM and Bazel passed 7,216 integer comparisons per
target and mode, plus 5,598 original math, geometry and value cases. A
release timing of a million recurrence iterations took median 3.204 ms
with FTLS --no-optimize and 2.278 ms with default optimization. Swift -O
took 1.196 ms. Disassembly confirmed CSEL and the shifted ADD. See
Documentation/Benchmarks.md for all samples. The lease was released.

## Stable native object layouts

Scalar sessions patch the cached Mach-O or ELF text only when declarations,
function sizes and call relocations remain stable. All other cases use
the complete object writer. Nimbus Linux passed Tools/CI.swift, 54 tests
and 11 parser groups, including target changes, partial failure recovery,
relocation changes and retained snapshots.

On 100,000 generated lines, FTLS Explicit with default optimization
took 3.122 ms to recompile an edit that grew the text, then 0.462 to
0.509 ms for six more edits with stable layouts. Each object matched
a clean build. See [ObjectEdits.txt](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/ObjectEdits.txt).

## Link inputs with many relocations

Nimbus Linux passed Tools/CI.swift, SwiftPM, 54 tests and 11 parser
groups, Bazel, and direct execution of the three balanced call-tree
images. For 100,000 calls and a 9,200,096-byte intermediate generated
with FTLS default optimization, median linking took 0.952 ms from
resident data, 1.159 ms with mapping and 2.159 ms with a buffered
read. These warm-input observations exclude compilation and output
writes. See Documentation/CallTree.txt. The Linux lease was released.

## Apple Silicon cross-check

On Nimbus macOS the combined compiler passed 54 tests, 11 SwiftSyntax
groups and the FTLS library cross-build for iOS 17. In both optimization
modes 7,216 integer and trap cases passed and all 5,598 ThreeCore and
value cases matched Swift -Onone exactly. This run exposed a macOS 15
dependency in UTF-8 validation and debug worker stack exhaustion when
checking long expressions. Exact UTF-8 round trips and separating the
coalescing path restored the deployment target and stack test. A later
test also covers a malformed name on an unselected link entry.

The release compiler emitted Mach-O for 20,000 generated lines in a
median 16.75 ms on one thread in memory. See Documentation/AppleSilicon.txt
for samples and Documentation/Benchmarks.md for scope. The lease was
released immediately after the iOS build.

## Relink just the edited scalar files

A refreshed scalar index and the same entry let the linker check the
changed files alone. It checks every affected slot before rewriting any
instructions. Growth across a 16-byte boundary falls back to a full
layout. Nimbus Linux passed Tools/CI.swift with 55 tests, 11 parser
groups, SwiftPM, Bazel and native and Wasm execution. Seven edits to
100,000 generated lines took a median 0.521 ms to return an executable,
0.533 ms for ELF objects and 0.569 ms for Wasm. Each matched a clean
build and each executable ran successfully. See Documentation/Incremental.csv
for current trials. Superseded logs are linked at their original revision.

## Proof cases over input subdomains

A reviewed policy can additionally require an exact return value or
preservation of an original parameter in specified subdomains. Copies
preserve input identity. A branch merge keeps it only when both reachable
paths agree. Callers see only the base contract. The clamp example covers
every Int32 in three cases and rejects three incorrect implementations
that satisfy the base output bound.

Nimbus Linux passed Tools/CI.swift with 58 tests, 11 reference groups,
SwiftPM, Bazel, WebAssembly and native execution. Edits to the clamp
were tested for Wasm and both ARM64 object formats. The plugin left the
successful build bytes unchanged. See Documentation/Proofs.md.

## Loop jumps, triangle intersection and final execution checks

Unlabeled break and continue target the nearest loop. The range step runs
on each continue. The geometry probe now covers ray-triangle intersection,
UV interpolation and nested jumps. It uses two fixed triangles and omits
material culling and the original array storage. Negative tests include
a let initialized only before a break. The scalar suite also exercises
a short-circuit call while both select candidates are live. A disassembled
ARM64 probe showed the conditional branch, CALL26 relocation and CSEL.

On the final combined Nimbus Linux ARM64 tree, Tools/CI.swift passed
59 tests, 11 reference groups, SwiftPM and Bazel. Release verification
also passed 7,872 integer and trap comparisons and 5,796 ThreeCore and
value comparisons per backend and mode. Linux ARM64 exactly matched
Swift -Onone. Node validated and ran Wasm with maximum absolute error
8.94e-8. The separate wasm-validate tool was absent on this lease.
The Apple Silicon results above predate the final three follow-ups.
The Linux lease was released.

## Application builds, milestones 4 through 6

Baseline FTLS 89e1474. The two application sessions and Manager were
contacted. Use disposable Nimbus checkouts only. Pinned Storybook at
Isomer 66fcdc2fdf8b26561874a2d35164efa8038107ed and Visor at
158df38166e31433bd1bf235f0cb855191659a2c. The headless flag differs
between the two Bazel modules. Disable test-result caching and separate
baseline and candidate outputs. See [Roadmap.md](Roadmap.md).

The local implementation now includes the Reference inventory, scoped
ARM64 module exports and imports, output maps, response files, a JSON
worker and driver provenance. The integration check links two FTLS
objects from a split map and a second FTLS module into a Swift program,
including a return call into Swift. On Nimbus Linux ARM64 with Swift
6.4.2, SwiftPM passed 80 compiler, 17 reference and 5 inventory tests. Swift Testing
now observes a copyable interface snapshot from the noncopyable session.

The selectable toolchain uses rules_swift swift_import on interfaces
and links FTLS objects. The first application overlay lifts Storybook's
three SwiftHighlighter predicates and Visor's two hex decoders and two
QR layout functions. It records original declaration ranges and emits
direct integration probes for both compiler configurations. Added bounded
Compatible overload ranking, Unicode scalars, switch ranges and small
unsigned Optional returns. Bazel 9.1.1 executed ToolchainTests with
the worker strategy and the native build setting enabled. Re-exporting
the SwiftPM extension required explicit license and rules_swift mappings.

Additional candidate coverage under review includes four stateless
Storybook text view bodies and both members of Visor's ConnectionPath.
Swift still supplies witnesses, conformances, type metadata, SwiftUI
objects and ownership operations. The optional runtime handles borrowed
String inputs and owned returns. The action inventory reader, dependency
flags and standard symbol tests are in place. The SwiftPM driver checks
passed split objects, worker edits, a stock Swift 6.4 interface using
Swift::Int, bidirectional calls, Unicode and owned String returns. Node
executed Wasm and the ThreeCore native check matched all 5,796 cases.
These checks establish compiler behavior separately from the app builds.

A follow-up ARM64 comparison found a missing tuple suffix for one labeled
argument. Fixed that spelling and compared eleven exported and nine
imported function symbols with stock Swift object files on Nimbus. The
test covers no arguments, single arguments with and without labels,
mixed and fully labeled pairs, different scalar types and a Void return.
The host imports Swift's binary module and links only the FTLS definitions
of the consumer module. Both call directions passed.

## Storybook headless

On Linux ARM64 all five original headless targets passed, including 24
Storybook tests. Both the stock overlay and the FTLS overlay passed all
six targets with the added scalar classification test. The mixed worker
actions emitted three predicates and four text view bodies. The linked
definitions were present, all four text screens matched and an intentional
isDigit edit failed the probe at U+0039. Restoring it passed. See
[headless measurements](Documentation/HeadlessResults.md) for the action
inventory, timings and remaining host responsibilities. The faster isolated
compile action did not improve wall time for this edit.

## Visor headless

The unmodified application built and ran on Linux ARM64. Both feature-map
targets passed all 81 tests. Inventory covers five application modules.
The overlay now selects nine declarations. The CLI benchmark ran on the
exact extracted DigitParsing and SymbolLayout sources. String enum raw
values passed independent SwiftSyntax, edit invalidation, Unicode and
native Swift runtime checks. On the mixed build, all nine symbols were
linked into the app. All
81 feature-map tests and two extraction tests passed with stock and
mixed overlays. Twenty-five mixed chat replies matched the unmodified
fixture in the first measurement. Extended recording caught a first
reply missing “Waiting for approval” on both configurations. Later replies
matched. Both the clean and edit timings were slower end to end with the
mixed build, despite the smaller compile time for the selected module.
See [results and limitations](Documentation/HeadlessResults.md).

## Integer and collection interoperability

On Nimbus Linux ARM64, stock Swift matched the FTLS ARM64 and Node Wasm
integer programs at both optimization settings. The cases include
negative and oversized shifts, signed and unsigned narrowing, Int8
range endpoints and wildcard loops. The independent ARM64 array test
compared mutated arrays, snapshots, early returns, break and continue
and checked that the input buffer remained uniquely mutable after
10,000 calls. The subsequent temporary-value tests also passed for
nested calls, reassignment, conditional and switch results.

With the initial six QR helpers, the pinned Visor mixed extraction
target passed three Swift Testing tests. The QR comparison covered
65,536 byte pairs and 150 error-correction messages. All six
definitions appeared in the linked test executable. This check
predates the single-label mangling fix and the expansion to grid
captures and Bool arrays. It does not count as a new app build.

## Native text and optional values

On Nimbus Linux ARM64 at 44bad0d the root SwiftPM suite passed 85 tests.
Reference passed 20 differential and 5 inventory tests. The driver oracle
passed with Node and native execution. The disposable Visor overlay at
158df38166e31433bd1bf235f0cb855191659a2c selected 22 declarations.
Stock binary Swift modules resolved all 17 free-function exports in
SymbolLayout, TextHelpers and DigitParsing against FTLS objects.
Two host executables printed identical results for all 40 QR sizes,
message formatting, version labels with absent, empty and large builds,
Unicode paths and digit parsing. The host and runtime also passed with
AddressSanitizer and leak detection. FTLS machine code was uninstrumented.
These checks predate full application verification for these changes.

The new Visor workload harness matched all five checksums in five
alternating trials with optimized objects. It measures a single Swift
caller linked to each implementation. See Documentation/Applications.md.

A follow-up ARM64 test checked the order of a[a.removeFirst()] against
stock Swift at -Onone and -O. Both read the array after computing the
index. FTLS now does the same for local arrays. A relocation check of
a fresh mutable Int array with a[i] = a[0] + a[i] and a.count + a[i]
showed three gets, one set, one count and one final release with no
copy calls. All 85 compiler tests, the driver oracle and nine Visor
workload pairs passed. Shared host timings varied between leases.
There is no evidence yet of a net runtime speedup.

On Nimbus Linux ARM64 the expanded native integer oracle passed
8,394 cases per optimization mode. The matrix checks all 64 pairs
of signed and unsigned fixed-width integer types using Swift exact
conversion as the reference and observing native traps. Node also
checks Int32 to Int8 and UInt32 to Int16 at and beyond their boundaries.
A Linux array stress check passed for stock Swift and both FTLS modes.
After warming the allocator, 1,024 calls each to mix, advanced and
choose stayed below 16 MiB of RSS growth. This detects sustained growth
of large buffers and cannot prove individual retain counts.

## Interleaved module edits

The Nimbus Linux ARM64 debug and release driver checks passed 25 JSON
requests covering errors, recovery, alternating modules, fresh sessions
and eviction. A 31-round release replay of the pinned Visor modules
reused 14 of 17 functions on comment edits and verified byte-identical
objects. Three incremental requests took a median 3.976 ms against
4.290 ms fresh. See [measurement details](Documentation/HeadlessResults.md)
for the command-line parsing comparison and runtime costs.

## Inline transforms and shared-folder methods

The two parsers agreed on optional map, flatMap and a cross-element array
map. The Nimbus Linux ARM64 driver passed native calls to the transforms.
The pinned Visor overlay selected 24 declarations and matched all 19
public Swift symbols across the three free-function modules. A stock host
using the original SharedFolder and one using the wrapped source linked
to FTLS printed identical results at -Onone and -O. Cases included path
component boundaries, parent segments, Unicode and a long nested path.
The Linux memory stress check now includes 32 KiB strings, optional
members, reassignment during initialization and a mutating method whose
argument changes the receiver. The host and both FTLS modes passed.

## UTF-8 byte loops and switch alternatives

The pinned Visor overlay now selects 26 declarations. On Nimbus Linux
ARM64 both original Base64URL bodies compiled into TextHelpers. The
wrapper linked to FTLS at -Onone and -O matched the original stock
implementation over lengths 0 through 512, invalid inputs, both alphabets
and a sweep of 256 scalars. All 21 public Swift symbols across three
modules matched the optimized Swift objects. The five workload checksums
matched. SwiftPM passed 87 tests, Reference passed 20 differential and
five inventory tests, and the native and Node oracles passed including
a classification switch for all byte values. Testing caught a regression
in single-range Unicode switches. The fixed parser keeps those on the
existing expression path. Full mixed application verification is pending.

## Control-flow parsing and grouped switch labels

Applied the review follow-ups from #27. Control operands distinguish a
member named map or flatMap from a trailing closure. Parentheses allow
a nested transform. Switch results now accept grouped patterns and test
them in order. On Nimbus Linux ARM64 both parsers agreed on the property
and closure examples. All 87 compiler, 20 differential and five inventory
tests passed. Node and native execution matched stock Swift for grouped
implicit results over all 256 byte inputs at both optimization levels.
The compiler still diagnoses reversed literal byte case ranges.

## More static Storybook bodies

The Storybook overlay at Isomer 66fcdc2 now selects eight view bodies
and three highlighter functions. The custom font, label, fitting and
line layout examples retain the original struct source as input. On
a Nimbus Linux ARM64 lease the extracted view object exported all eight
getter adapters. The 85 SwiftPM compiler tests passed, including an edit
to a stored string constant which rebuilt only its own view. These
object checks do not establish rendering or full application results.

## Original source coverage and styled text

FTLS manifests now include the declaration name for each native symbol.
Nimbus Linux ARM64 link audits of relocatable objects found 26 mapped
Visor declarations and four generated adapters. Module counts were
VisorProtocol 15 across nine files and 109 lines, VisorUI ten across
one file and 63 lines, and VisorClient one across one file and seven
lines. Omitting SymbolLayout failed the audit. A duplicate source-map
entry also failed in the Swift caller integration test.

The pinned Storybook object audit found nine view bodies and three
predicates spanning 144 lines in two files. That includes styled Text
interpolation and color modifiers. SwiftPM passed the compiler tests.
The Isomer adapter was syntax checked. These object results are
independent of the pending full application build and screen checks.

## Visor enum getters and switch statements

On Nimbus Linux ARM64 at Visor 158df38, FTLS compiled AgentKind.title,
tool and startable and PushKind.title. Official Swift callers importing
the PathBodies interface agreed with the unmodified sources at -Onone
and -O for every declared case and the ori and openrouter wire aliases.
The relocatable object audit now maps 30 declarations across 13 files
and 198 original lines, including 19 in VisorProtocol across 11 files
and 128 lines. Four generated adapters stay outside the count.

Statement and expression switches now share pattern checking and code
generation. A sole break in a switch arm ends that arm. Continue still
advances the enclosing loop. SwiftPM passed 87 compiler tests and 20
parser comparisons. Grouped Int32 switch runs agreed with stock Swift
on ARM64 and Node Wasm, including early returns from a range loop.

## Headless response comparisons

Benchmarks compare-replies checks complete paired fixtures across launches
and separates first-response differences from later ones. On Nimbus Linux
ARM64 a changed first reply failed the CLI with one mismatch and a matching
follow-up. Restoring that reply passed. The SwiftPM tests and benchmark
oracles passed with checks for missing files, changed array order and
equivalent JSON key order.

## Layout views and worker instrumentation

The pinned Storybook object audit on Nimbus Linux ARM64 now maps 14
declarations and 185 original lines across three files. FramesStory and
LayoutPriorityStory use separate LayoutBodies.swift input. The 87 compiler
tests and 20 differential tests passed. ViewRuntime parsed successfully.
This remains an object audit until the app is built and run.

On the preceding 1eb4785 full Nimbus check, both FTLS worker actions
printed opt-in phase metrics. Rebuilding Measurements without timing
output produced byte-identical object, metadata, interface and manifest.
Only the response file dropped the timing flag.

## Qualified calls across modules

Nimbus Linux ARM64 passed the full compiler check with 88 SwiftPM tests,
20 differential cases, five inventory tests, Bazel, native execution
and Node Wasm. A Swift host called FTLS code which used module-qualified
calls into both an FTLS module and Swift implementations, including an
optional UInt16 return. The rules_swift test now qualifies both a scalar
and an Array call. Separate tests cover two imports exporting the same
name, shadowing, argument labels and per-file visibility on both ARM64
targets in all three modes.

The expanded worker CI step passed separately. It checks all eight declared
outputs of Measurements and Report for byte equality with phase timing
disabled and enabled. The Storybook overlay help now counts eleven views.

## Expanded application correctness

[Full measurements and ranges](Documentation/HeadlessResults.md#expanded-headless-verification)
at FTLS 321accd, Isomer 66fcdc2 and Visor 158df38. Each Nimbus Linux
ARM64 lease built the mixed configuration, ran tests, captured replies,
then rebuilt the overlay with stock Swift and repeated the checks.
The shared host was under load, so performance comparisons are deferred.

* Storybook linked 14 original declarations, three files and 185 lines
  via two FTLS worker actions. All six Bazel targets passed in both
  configurations, including 24 Storybook tests. All 66 paired headless
  JSON responses matched across eleven stories.
* Visor linked 30 original declarations, 13 files and 198 lines via five
  FTLS worker actions. Four generated adapters are excluded. Both builds
  passed 81 feature-map and three extraction tests. All 25 paired chat
  replies matched in this sample.

The host still builds each app's entry point, most Swift code and the
link. The reports count original declaration ranges, including braces
and comments. They do not measure how much code executed.

## Worker regression checks

A stored Numbers property wins over an imported module of the same
name inside a method. The ARM64 caller oracle distinguishes the field's
result (12) from the module's (10). A warm remote cache initially
left the intermediate worker artifacts absent after a passing test.
The CI command now requests those two modules' files explicitly. On
Nimbus, both worker tests had remote hits and all eight outputs matched.

## Stock Swift interfaces and check-only workers

At `5db9b5a2c8f69afaa418d764b909e7f5fe7426c8`, Nimbus Linux ARM64
passed `swift Tools/CI.swift` with 91 SwiftPM tests, both reference suites
(20 and 5), Bazel and independent Wasm validation and execution in Node.
The optional WABT validator was absent.

A stock Swift test passed an integer array through Report (Compatible,
two alternatives per function) and Measurements (Explicit) into a
stock Swift library, and received its String result back through both
FTLS modules. The manifests recorded the expected profiles and direct
imports, including Swift 6.4.2's `HostUnits.swiftinterface`. Both
worker timing settings produced identical declared outputs. This
[toolchain option](Documentation/Applications.md#calling-a-dependency-built-by-stock-swift)
accepts the supported free-function interface subset only.

The worker rejected a caller after its imported result changed in place
from Int to Bool. Restoring the interface reused the original checked
caller. Check-only requests reported zero encoding and linking time.
SwiftPM also verified plugin failure after edits, changed signatures,
file removal, body reuse and byte equality with a clean compile after
a check. No wall-time improvement is inferred from the phase counters.

## QR remainder investigation

The [cross-link experiment](Documentation/HeadlessResults.md#isolating-the-qr-remainder-cost)
matched all 465 bytes and checksums in all four combinations before
and after optimization on Nimbus Linux ARM64. A release-speed comparison
still needs quiet hardware. The multiplier went from 131 to 62 emitted
instructions, with zero remaining stack accesses. The stock Swift,
FTLS ARM64 and Node Wasm oracles agreed on the new shift workload in
both optimization modes, including shifts at the operand width and
negative counts.

The multiplier oracle compares every one of the 65,536 byte pairs with
stock Swift, including both zero and maximum operands. Separate signed
and unsigned multiply-assignment probes check representable results and
overflow traps across all four widths. Nimbus ARM64 passed 9,050 native
integer cases and Node passed 8,528 at each optimization setting.

## Paired application runner and ARM64 checks

The Linux [measurement command](Documentation/Applications.md#paired-application-measurements)
alternates stock and mixed builds on the same checkout. Each pair edits
the same source text, checks the compiler and cache state in the Bazel
execution log, verifies linked FTLS symbols and compares all nine
headless replies. The first Storybook rehearsal exposed a second digit
range in isIdent. The edit now targets isDigit specifically. Regression
checks exercise both pinned edit forms, ambiguous input and run order.

The native oracle now compares FTLS with stock Swift compiling the same
functions for all six Float and Double comparisons, including NaN on
either side. It also checks eight and nine integer arguments, overlapping
temporaries and a saved value across zero, one and thirteen iterations.

On Nimbus Linux ARM64 the Storybook rehearsal completed three pairs on a
warm Bazel server. All six edits used the expected uncached compiler
actions and all 27 JSON pairs matched. Each mixed binary contained all
14 mapped declarations. The source matched its backup afterward. This
was a correctness check under load. An earlier cold prepare succeeded
but its server inherited Foundation's process completion descriptor.
The Linux runner marks extra descriptors close-on-exec in the Bazel
client so the daemon cannot hold the parent open.

At FTLS 28017b2 the release runner then completed three Visor pairs
unattended from a fresh Nimbus lease under load. It started Bazel before
the first build, verified all six uncached edits to hexValue, recorded
60 guest load snapshots and restored the source byte for byte. Each
mixed run linked 30 original declarations plus four generated adapters.
All 27 chat reply pairs matched. Both rehearsals exclude timing claims
and cover one headless fixture per app.

The same revision passed swift Tools/CI.swift on Nimbus Linux ARM64,
including the new stock Swift oracles in both optimization modes.
Disassembly confirmed immediate conditional branches after Float and
Double comparisons, reuse of x8 with eight arguments, a stack load for
the ninth argument and stack storage for the overlapping products.
Node provided independent Wasm execution. WABT was absent.

## Bounded products and array updates

The value optimizer recognizes nonnegative product bounds from unsigned
types, positive masks, literals and conversions. It retains the checked
operation for uncertain signs or overflowing upper bounds. Tests compare
the emitted objects against wrapping products across Wasm, ELF and Mach-O,
including exact maxima, the first overflowing products, a 64-bit bound
overflow, a negative mask and reassignment. Node also checks the traps.

The optimized native path uses a single Swift helper for built-in
integer array subscript XOR assignment. The stock Swift caller checks
all byte masks, alias preservation and a mutating index expression.
The test inspects call relocations because the object symbol table
lists even unused imports. The [QR follow-up](Documentation/HeadlessResults.md#bounded-products-and-array-updates)
details the remaining checked product and the array calls.

## Storybook grids and shapes

FTLS now lowers stateless ZStack, Grid and GridRow calls, uniform numeric
padding and five filled shapes for the opt-in Isomer adapter. Repository
checks passed on Nimbus Linux ARM64 via `swift Tools/CI.swift` including
SwiftPM, Bazel, SwiftSyntax differential tests, native execution and
independent Wasm execution with Node. WABT was unavailable. The new array
probe also verified exactly one observable right-hand-side evaluation
before a bounds trap at indices -1 and 1 of a one-element array in stock
Swift and in FTLS with optimization off and on.

Both Storybook configurations passed all six Bazel test targets.
All [84 reply pairs](Documentation/HeadlessResults.md#storybook-stacks-grids-and-shapes)
matched. The two workers contributed 17 original declarations from
four files spanning 241 lines. Shape rendering and frame layout remain
unverified.

## Storybook headless geometry

[All six paired layouts](Documentation/HeadlessResults.md#storybook-geometry)
matched in a fresh Nimbus run. The new probe exercises Grid, Stacks
and BasicShapes through Isomer's layout service at two window sizes.
A test-only observer in each disposable checkout reports unnamed
shapes and their fills after layout. All four grid rows aligned.
The adapter needed no change. The comparison leaves pixels untested.

## Visor client and interface helpers

Fast and Compatible can initialize mixed managed and scalar bindings from
literal tuples and conditional tuple literals. Explicit rejects these
inferred bindings. The native runtime can also copy the first component
of a split into a String with a literal fallback. This avoids exposing
Substring storage through the ABI.

At `5efbfc5438da1e054c77bcc3fa91f232fb8883fd`, Nimbus Linux ARM64 passed
`swift Tools/CI.swift` including SwiftPM, Bazel, SwiftSyntax differential
checks, worker output comparisons and Node Wasm execution. WABT was
unavailable. The ARM64 host checked borrowed and owned results, discarded
strings, a division by zero in the unselected branch, empty components,
Unicode and long input in both optimization modes against stock Swift.
The driver compiled both new helper modules extracted from Visor
`158df38166e31433bd1bf235f0cb855191659a2c` in Fast mode.

The rebased FTLS code at `ff810f4bdf697f57bdeae3d70dbc0f6bd71b34ef`
passed the full Linux ARM64 repository checks and a fresh
[paired Visor build](Documentation/HeadlessResults.md#visor-client-and-interface-helpers).
Both configurations passed 81 existing tests and 3 extraction tests
uncached. All 25 paired chat replies matched. Seven FTLS worker actions
supplied 37 original declarations spanning 222 lines in 20 files. Each
new helper has direct test coverage. Most app code still uses stock
Swift. Timings from this shared host are excluded.

## Inline projections and application profiles

On Nimbus Linux ARM64 at `fa0176452705d195abedddffd1b56f71ca69e848`,
`swift Tools/CI.swift` passed 95 SwiftPM tests, 20 differential and 8
inventory tests, Bazel, native comparisons and independent Node Wasm
execution. WABT was absent. The stock Bazel toolchain test was cached.
The two mixed worker runs executed uncached with identical outputs.

The native parser and SwiftSyntax adapter agree on immediate property
key paths and parenthesized predicates. Native execution checked captured
array mutation, compactMap ordering, managed optional fields and early
exit before a division by zero. The scalar projection ran against the
stock result on ARM64 and in Node. General stored key paths, arrays of
records and escaping closures remain outside this subset.

The [three-profile scan](Documentation/Applications.md#profile-comparison-on-application-sources)
used 310 tracked files from four source groups. It identified 42 isolated
candidates in both Fast and Compatible and 34 in Explicit. No additional
linked coverage or whole-application speedup follows from these checks.

## Native String arrays, optional chains and static enum properties

FTLS `b56e7be74cde27a3608e695557412081a2208b1c` passed
`swift Tools/CI.swift` on Nimbus Linux ARM64 with Swift 6.4.2.
SwiftPM ran 98 tests, the reference package ran 20 differential and
8 inventory tests, and Bazel passed both test targets. The two uncached
worker runs produced identical outputs with timing enabled and disabled.
Node validated and executed Wasm. WABT was unavailable.

The native checks at `-Onone` and `-O` compared stock Swift with FTLS
on optional String arrays across the module boundary. They exercised
copy-on-write, returning an array and a two-word String from removeFirst,
heap-backed Unicode values, early loop exits and a repeated allocation
check with a 16 MiB RSS growth limit. The Bazel fixture passes an array
of formatted integers between two FTLS libraries and compares the joined
result with a stock Swift dependency. ARM64 and Node both matched Swift
on chained struct reads and a method argument that would divide by zero
if evaluated on the nil path.

The [standalone PushKind comparison](Documentation/Applications.md#standalone-pushkind-comparison)
used the unchanged 39-line VisorProtocol file from Visor
`158df38166e31433bd1bf235f0cb855191659a2c`. Explicit, Fast and Compatible
each emitted title, waiting and everyKind. The Swift host verified all
six titles, the legacy constant and the seven strings in order. The
system linker warned about a writable and executable load segment in
both the mixed probe and a separate stock-only build. Repeating the
stock-only PushKind link on Nimbus image `local/ci:24` reproduced
the warning with Swift 6.4.2 and `/usr/bin/aarch64-linux-gnu-ld.bfd`,
GNU ld (GNU Binutils for Ubuntu) 2.46.

The [updated scan](Documentation/Applications.md#profile-comparison-on-application-sources)
found one additional candidate per profile. The Visor headless overlay
still selects only the title getter from this file. No new application
coverage or speed measurement is claimed. JSONValue arrays, general
payload enums, stored key paths and mutation through optional chains
remain open.

## Associated values and Visor connection state

At `7c772c82542978edf2b558ec0bbf75d9de5b5483` FTLS compiled the
unmodified enum from lines 16–41 of VisorClient's
`AgentServerConnection.swift` at Visor
`158df38166e31433bd1bf235f0cb855191659a2c`. The
[standalone comparison](Documentation/Applications.md#standalone-connection-state-comparison)
exercised label and wantsAuthentication on all six cases with empty,
short Unicode and heap-backed strings. Both getters matched stock Swift
in Explicit, Fast and Compatible at `-Onone` and `-O`. Swift owned the
host enum. FTLS received the declaration-order tag and a separate String.
This is one isolated candidate with two getters. The linked application
coverage is unchanged.

Private enums can store a single unlabeled value per case. Cases with
the same payload type share storage and generated ownership and equality
code. Tests cover skipped guard conditions, reassignment while a bound
value is live, updates to a case type across files, nested payloads and
invalid patterns. Scalar cases execute on ARM64 and Wasm. A recursive
JSONValue representation and the enclosing observable connection class
are still outside this subset.

The first repository run had one obsolete negative test for an enum
with an Int payload. That test now checks a missing argument to its
case constructor. At `96b6ca8253cdb33f0a498c18c564bd313f10f5f0`
Nimbus Linux ARM64 passed `swift Tools/CI.swift` with 102 compiler,
21 differential and 8 inventory tests. Bazel passed both suites
(the stock toolchain test was cached) and both mixed worker runs
executed uncached with matching outputs. Node executed the Wasm
comparisons. WABT was unavailable.

## Storybook Bool state and toggle bindings

At `066a7d9ead852de895e50e2f93a069d50c9b138c` on Nimbus Linux ARM64,
`--views --controls` extracted the unmodified ToggleStory declaration
from Controls.swift at Isomer `66fcdc2fdf8b26561874a2d35164efa8038107ed`.
The generated witness retained the three private state properties and
passed their projections in declaration order. FTLS compiled the body and
the [recording host](Documentation/Applications.md#storybook-bool-bindings)
passed all eight initial states and 24 simulated actions per optimization
mode (`-Onone` and `-O`). This checks toggle slots, the disabled flag,
titles, the Bluetooth icon and both interpolated status values after
each change.

All four extracted view files compiled together to 15 native body exports.
The 48 distinct imported runtime symbol names matched the adapter's
declarations. The stock frontend parsed the adapter and generated host
source. This run did not type-check the adapter against Isomer or exercise
real SwiftUI bindings, layout, event dispatch or state lifetime.
Linked Storybook coverage remains at the previously verified 17 original
declarations. The existing `--views` selection is unchanged.

The same revision passed `swift Tools/CI.swift` on Nimbus with 105
compiler tests, 21 differential tests and 8 inventory tests. Bazel
passed the compiler suite and reused the cached stock toolchain test.
Both mixed worker runs passed uncached with matching outputs. Node
validated and executed Wasm. WABT was unavailable.

### Toggle title compatibility

Source review at Isomer `66fcdc2` confirmed that the literal toggle
initializer converts the title to String before creating Text. The
FTLS adapter preserves that behavior. The [binding notes](Documentation/Applications.md#storybook-bool-bindings)
record the difference from Apple's localization behavior and a separate
Markdown check for the next application run. The recorder verifies
title bytes only. Rendering and translation lookup remain unverified.

### C and Objective-C roadmap

The [roadmap](Roadmap.md#c-and-objective-c) now separates importing
headers from compiling implementations. At Isomer `66fcdc2`, the
`swift_ffi` host declares its C entry point in `run.h` and calls it
from `smoke.c`. Its implementation in `run.cc` remains a separately
compiled C++ dependency. These are planned integration checks. No
new frontend or application coverage is claimed.

## VisorProtocol whole-module work

The [whole-module overlay](Documentation/Applications.md#compiling-all-of-visorprotocol)
routes Visor's unchanged source glob directly to FTLS. This effort has a
separate source pin and acceptance criteria from the earlier extraction
tests. On Linux arm64 with Swift 6.4.2, stock compiled all 124 inputs in
one action. FTLS at 5aff5dc parsed 88 independently (164 explicit bodies
including accessors). The Bazel action graph showed one
FTLSCompile for the native target. Its actual parameter file contained
exactly the 124 tracked Swift paths, once each. Both the worker and the
standalone driver stopped at the initial value of a stored property in
AgentCatalog.swift at line 17. Parser support for dictionary
literals, failable initializers and conformance clauses does not yet
implement their semantics.

As a separate ABI probe, FTLS compiled the complete original VersionTitle.swift
with its public enum and static method. An official Swift client imported
the FTLS textual interface and matched the stock output on 30 combinations
of short, long, Unicode, empty and optional strings at each of `-Onone`
and `-O`. A client object compiled against the **stock** module also linked
to the optimized FTLS implementation and runtime without the stock object,
and matched all 30. This covers the method calling convention. Reflecting
on `VersionTitle.self` still needs type metadata and a nominal descriptor.
The full module, consumer build and application tests remain outstanding.

Nimbus Linux arm64 passed `swift Tools/CI.swift` at 5aff5dc. SwiftPM
ran 107 tests, Reference ran 8 inventory and 23 differential tests,
and Bazel passed the default and both FTLS worker runs. The two workers
produced identical artifacts. Node validated and ran Wasm independently.

### Namespace metadata and model defaults

On ARM64 Linux, FTLS now emits metadata for an exported caseless enum
namespace. An official Swift client linked separately against the stock
and FTLS objects for the original VersionTitle.swift. Both reported
`VisorProtocol.VersionTitle`, resolved the mangled name to that same
type and agreed on size zero and stride one. The four public symbols
matched, including the descriptor, metadata and accessor. The stock and
FTLS 30-case output comparisons still passed in both optimization modes.
The multi-file driver test checks three namespaces against stock symbols
and exercises both whole and split objects. This is ELF support only.
Enums with cases and structs still need their own layouts and witnesses.

Both parsers now handle typed stored defaults, static integer and string
literals on structs, keyword labels and `first(where:)`. The value checker
initializes literal fields before explicit initializers. Defaults with only
an implicit memberwise initializer are diagnosed. Supported native arrays
can short-circuit on a matching item and transfer ownership of a String
result. Tests include a divisor of zero after a match, long strings,
overwriting an initialized array, and invalidation on a field edit.

At 80c7d1a on the same Visor pin, the FTLS worker again received exactly
the 124 tracked sources. The native parser accepted 97 files independently.
The first failure in the Bazel build moved to AgentKind.swift at line 30,
the enum's failable initializer. Of the files tried as standalone modules
only VersionTitle.swift emitted an object. Many inputs depend on other
files. The whole module and Visor consumers remain unbuilt.

Nimbus Linux arm64 passed `swift Tools/CI.swift` at 80c7d1a with
109 SwiftPM tests and 8 inventory and 23 differential tests in Reference.
Bazel's default and both worker runs passed, the worker artifacts matched
and Node validated and executed the Wasm output.

### Protocol model constructors

The ARM64 value checker and Wasm path now lower failable struct and enum
initializers in FTLS's internal convention. Success returns a present
optional. Failure releases initialized fields and local owners and returns
nil. Conditional ownership that would need runtime initialization flags
is diagnosed. A String-backed enum can look up a raw value or delegate to
that initializer. The constructor tests use an unknown value, aliases,
a long Unicode raw value and a stored String followed by a failing guard.

The parsers also handle nested model structs, qualified extensions, enum
subscripts, `else if`, `while let`, plain `throws` and `try`. The checker
rejects throwing functions. No error result ABI or Codable synthesis is
claimed. String switch cases compare through FTLSRuntime. While bindings
are scoped to each iteration, including cleanup on a failed condition,
break or continue. Native array first and last projections are optional.

On the pinned original Visor sources, 104 of 124 files parse independently
and only VersionTitle.swift emits a standalone object. The first parse
error moved from AgentKind's initializer to the private static method in
AgentMessageMarkers.swift at line 49. All model tests above use internal
FTLS layouts. Exporting the models and their witnesses to Swift and
building the Visor application against them remain open.

On Nimbus Linux arm64 `swift Tools/CI.swift` passed at c60b2db (identical
tree to dc5689d after applying the commits to merged main). SwiftPM ran
112 tests, Reference ran 8 inventory and 24 differential tests, and Bazel's
default and FTLS worker runs passed with matching worker artifacts. Node
validated and ran Wasm. Separately Node checked a failable Box initializer
for every integer from -2048 to 2048 in each optimization mode. Bazel's
VisorProtocol action received the exact 124 tracked inputs and reached
the same error as the standalone driver.

## VisorProtocol member access and partial ranges

Both parsers preserve member restrictions. The checker handles private
members in a type and its same-file extensions, fileprivate members within
a file, and access to synthesized memberwise initializers. File-scoped
types and lazy static initialization are parsed but diagnosed during
indexing. Switch cases can contain multiple statements. A String switch
requires a default and compares canonical equivalents through Swift's
String equality.

The ARM64 runtime path supports String.firstIndex(of:) with a single
scalar literal, startIndex, index(after:) and immediate conversion of a
partial slice to String. Internal indices hold UTF-8 offsets in a distinct
type. This does not provide public Swift.String.Index ABI or general
Substring storage. Array.firstIndex(where:) short-circuits on a match.

At efc8dda the pinned Visor worker and the standalone driver both stopped
at AgentRoute.swift line 28, a labeled tuple result. The worker parameters
matched all 124 original paths. 111 files parse separately, up from 104.
AgentMessageMarkers.swift parses but checking it alone stops at its
StringProtocol extension. Only VersionTitle.swift emitted a standalone
object. No complete VisorProtocol object or application build yet.

Nimbus Linux ARM64 passed `swift Tools/CI.swift` at efc8dda and again at
aa93af0 after tightening switch break handling. SwiftPM ran 114 tests
plus 8 inventory and 25 differential tests. Bazel passed default and
worker tests. The ARM64 checks include canonically equivalent String
switch patterns and slicing beside multi-scalar emoji. An independent
Node run checked 8,193 inputs to a private helper with switch blocks and
41 loop lengths with break and continue in each of Fast and Compatible.
The standalone protocol results were unchanged at aa93af0.

## VisorProtocol parser coverage and byte enum ABI

On Nimbus Linux ARM64 at ee3a38c, the native parser accepted all 124
original files at Visor 9472e05. The optional application corpus test
compared them against the SwiftSyntax adapter. All 124 snapshots matched,
including node kinds, payloads and byte offsets. The snapshots cover the
FTLS syntax representation. They do not check Swift semantics. Reproduce
with a clean copy of the pinned source directory.

```sh
FTLS_DIFFERENTIAL_SOURCES="$VISOR/libraries/visor_protocol/Sources" \
  swift test --package-path Reference --filter applicationSources
```

The whole-module driver now reaches AdminAuditEntry.swift line 8 and
diagnoses the unsupported Codable conformance. This was also the first
diagnostic for 51 standalone files. Only VersionTitle.swift emitted a
standalone object. No complete VisorProtocol object or application build
yet. Optional try, nonliteral static initializers and restricted setters
now have syntax representations. Their general implementation is pending.

The value checker handles filtered loops, guarded switch patterns, labeled
tuple results including managed fields, optional locals and scalar
accumulators in array reductions. Node checked 1,153 inputs in Fast and
Compatible for filtered loops, switch guards and optional tuple results.

The Linux ARM64 runtime path now emits metadata and value witnesses for
internal payload-free byte enums with 2 through 256 cases. Swift clients
used a declaration module from official Swift and linked whole and split
FTLS objects. Tests cover reflection, dynamic casts, direct String raw
value and allCases access, and generic nested optionals. Stock Swift
confirmed the layout boundary at 255 and 256 cases. A separate four-case
fixture matched stock output at -Onone and -O. Public enum interfaces,
protocol witness tables and public struct ABI remain open.

The pinned Bazel worker at ee3a38c received exactly the 124 tracked
paths, with no source edits. It failed on the same Codable conformance
as the standalone driver. The headless application requires a successful
module build and a runnable client before it can pass this milestone.

The headless action graph had one FTLSCompile, one
SwiftCompileModuleInterface and 106 SwiftCompile actions. The new
Compatibility audit traced the FTLS interface to VisorClient and
found no second implementation action. This is analysis evidence
only. No worker manifest was available because compilation failed.

Nimbus Linux ARM64 passed `swift Tools/CI.swift` at ee3a38c with 117
SwiftPM tests, 9 inventory tests and 29 differential tests. Bazel
passed the default tests and both worker runs with matching outputs.
Node validated and executed Wasm. The application corpus test ran
separately with the pinned sources.

## Importing String enums from VisorProtocol

On Nimbus Linux ARM64 at 3949006, FTLS compiled the original
AgentPlace, SessionPlacement, AgentState and SessionOrigin files together
from Visor 9472e05. The official Swift frontend compiled the resulting
textual interface. The test client linked the FTLS object and runtime.
A separate stock build used the same sources and client. At -Onone and
-O the clients agreed byte for byte on JSON, decoded each other's output,
and agreed on the DecodingError category and coding path for a wrong type,
null and an unknown case under a dictionary key and array index. Each
client also checked type lookup, Set uniqueness, Dictionary lookup and
equal values with equal hashes. Hash values were compared only within
one process. See [the two-file import](Documentation/Applications.md#testing-the-two-placement-enums-in-isolation).

The implementation covers top-level, payload-free String enums of
2 through 256 cases. FTLS emits raw accessors, metadata, protocol
descriptors and witness functions. The runtime uses single-value containers
for synthesized Codable. This requires the Linux ARM64 runtime path.
FTLS module metadata version 3 records these declarations. The textual
interface exposes rawValue, init(rawValue:) and, when applicable, allCases.
Split objects carry the records of their source even if it contains no
functions. The manifest's per-file symbols and declarations arrays still
enumerate functions only, so these arrays can be empty for an enum file.

The pinned census parsed 124 files and emitted five standalone objects,
the four enum files plus VersionTitle. Whole-module compilation still
stops at AdminAuditEntry.swift line 8. Struct Codable synthesis, nested
types, custom protocol implementations and public instance methods remain
outside this test. The complete module and Visor application are pending.

A separate Bazel rule in the disposable Visor checkout used the original
AgentPlace and SessionPlacement paths. The first link exposed missing
case tag symbols under library evolution. After exporting the protected
32-bit tag constants at 3949006, an official Swift binary linked through
rules_swift, read the stock JSON and matched the stock client's output.
The full worker independently received exactly 124 tracked paths and
reached the same struct diagnostic as the standalone compiler.

An official Swift consumer exercised a 255-case and a 256-case String
enum through the FTLS interface. At -Onone with a whole object and -O
with split objects, the first and last cases initialized and an unknown
raw value produced nil. This includes the second-byte discriminator of
the 256-case optional. Generic calls also exercised the raw initializer,
equality, hashing, collection conformance of AllCases and Codable.

At 3949006 Nimbus Linux ARM64 passed `swift Tools/CI.swift` with 118
SwiftPM tests, 9 inventory and 29 differential tests. Both Bazel modes
passed, including the new WireValues client and both worker settings.
The separate corpus test matched 124 of 124, and Node ran 1,153 additional
loop and tuple checks per profile.

## Importing keyed records from VisorProtocol

On Nimbus Linux ARM64 at c87f5ec, FTLS compiled the original ImageSize
from Visor 9472e05 in isolation and together with AgentPlace, AgentState,
SessionOrigin, SessionPlacement and VersionTitle. For each build the
official frontend compiled the emitted interface, then an official Swift
client linked the FTLS object and runtime. A separate stock build used
the same original inputs. At -Onone and -O the clients decoded each
other's ImageSize arrays, produced identical sorted JSON and agreed on
the error category and path for missing, null and mistyped fields nested
in an array under a dictionary key. They also checked mutation, reflection,
integer extremes, Set and Dictionary. The [one-file example](Documentation/Applications.md#testing-a-keyed-record)
printed `{"height":1080,"width":960}`.

Interface version 4 adds frozen public structs with up to four words of
Int and Int? storage. The object carries field offsets and names, value
witnesses, keyed Codable and requested equality and hashing conformances.
The initializer runs the original body. An early client link exposed a
difference between the symbol for synthesized equality and the operator
name used by the textual interface. Both now resolve to the same code.

A separate stock comparison of the WireValues records at both optimization
levels covered nil omission, missing and null optionals, a defaulted let
that ignores input, a required var despite its default, and CodingKeys that
rename, reorder and omit fields. It also exercised direct Codable methods,
indirect protocol requirements, nested optionals and copies through Any.
The comparison checked hash consistency within each process.

The parser comparison matched 124 of 124 files. Six standalone compilations
succeeded. The first error in 44 standalone files concerns Codable. The
whole module still stops at AdminAuditEntry.swift line 8. Public nested
enums, managed fields, initializer parameter defaults and the JSONValue
conversion are among the remaining requirements for that type.

A separate Bazel target in the disposable pinned checkout compiled the
same six originals with the FTLS worker. Its manifest named all six
paths and an official Swift binary matched the stock client on the same
JSON file. The independent full worker's parameter file contained exactly
the 124 tracked Swift paths and it produced the same diagnostic. Neither
the full VisorProtocol module nor the application passed this gate.

At c87f5ec, `swift Tools/CI.swift` passed 119 SwiftPM tests, 9 inventory
tests, 30 differential tests and the default Bazel tests. Both FTLS worker
modes passed with matching outputs. A direct Swift client exercised whole
and split record objects at -Onone and -O respectively, including an
initializer that swaps the input fields. Node ran 1,153 additional Wasm
loop and tuple checks in each of the Fast and Compatible profiles.

## Owning String fields in VisorProtocol

At 3c8daac on Nimbus Linux ARM64, FTLS compiled 11 original files from
Visor 9472e05 as one module. DirectorySession, MigrationFile, RelayEndpoint,
SessionBackupItem and SlashCommand join the previous six. The official
Swift client imported the FTLS interface. Under Bazel its output matched
the stock client. The Compatibility audit checked both the action graph
and worker manifest, matched all 11 original paths, and traced the
interface to the ImportedModels consumer. See the [five-record example](Documentation/Applications.md#testing-records-with-owned-strings).

The five new files were also compiled as whole and split objects, with
official clients at -Onone and -O in both cases. Stock and FTLS decoded
each other's sorted JSON and agreed on missing keys, type errors and
coding paths. A long String passed through a decoder that failed on the
second field. A separate loop exercised copies, self-assignment through a
generic identity function, pointer moves, assignments, setters, in-place
mutation, arrays, Dictionary, Set and Any. Each loop ran 2,000 times.

The first implementation leaked the decoder and the String arguments of
public initializers. The native String's reference count went from 1 to
2,001 after the failed decodes and to 24,001 after the collection loop.
The official compiler's SIL showed that initializers consume those inputs.
The runtime now consumes the decoder. The public entry releases owned
argument references after the FTLS body borrows them. The count stayed
at 1 after each loop in all four comparisons. This checks the tracked
allocation, without making a process-wide leak claim.

The inline record checks covered size/stride pairs 9/16, 17/24 and 24/24,
arrays, nested optionals and copies through Any. The mixed record checks
included a Bool followed immediately by another field in an enclosing
struct, verifying the last byte of a 41-byte value. The five-record
documentation example printed `2 41`.

The full Bazel action still receives exactly 124 tracked Swift sources and
stops at AdminAuditEntry.swift line 8. In isolation, 11 files emitted
objects and 39 had a first diagnostic about Codable. The full Visor build
and downstream tests remain open.

At 3c8daac, `swift Tools/CI.swift` passed 121 SwiftPM tests, 9 inventory
tests, 30 differential tests, default Bazel tests and both worker modes
with matching outputs. The application corpus matched all 124 parser
snapshots. Node ran 1,153 additional Wasm checks in each of Fast and
Compatible.

## Calling public String enum members

On a Nimbus Linux ARM64 lease, eba871f compiled 14 original files of Visor 9472e05 together.
AdminStay, ConnectionPath and ContainerState join the previous 11.
The stock Swift client read every title, label and optional hour value
and called matches on each path for 11 addresses, including long and
Unicode inputs. The output agreed with a stock module for both whole
and split FTLS objects, each with -Onone and -O clients. The client
also called title through a generic protocol requirement.

Reading the four layout fields of each value witness table through the
Swift metadata pointer gave identical values for stock and FTLS. The
size/stride pairs were DirectorySession 49/56, MigrationFile 41/48,
SessionBackupItem 49/56, SlashCommand 48/48 and RelayEndpoint 64/64.
All five had 4,096 extra inhabitants and flags 0x02030007. The high
bit here is [IsAddressableForDependencies in Swift 6.4.2](https://github.com/swiftlang/swift/blob/swift-6.4.2-RELEASE/include/swift/ABI/MetadataValues.h#L166).

The first Bazel client trapped in ConnectionPath.title. LLDB showed
that the protocol witness left the receiver in x20 as an address, while
the new getter read the low byte of x0. The same client using a
precompiled module had passed. Marking the exported enum @frozen in the
Swift interface fixed the layout disagreement. A key path also exposed
a missing Swift property descriptor. FTLS now emits that descriptor on
the computed getter's owning type.

The corrected Bazel client matched stock. Compatibility verified all
14 paths in the FTLS action and manifest and traced the interface to
ImportedModels. A direct text-interface client also checked the getter
through a generic protocol on all 256 case tags, a key path to an Int?
and a String-returning method with self in the last argument register.
A two-file extension compiled and linked with its method file first.

The separate full-module worker received exactly the 124 tracked paths
and failed at AdminAuditEntry.swift line 8 on Codable. The full app build
and tests remain open. All 124 parser snapshots matched. Node ran 1,153
additional Wasm checks in each of Fast and Compatible.

At eba871f SwiftPM passed 122 compiler, 9 inventory and 30 differential
tests. The default Bazel suite and both sets of ABI and independent
Wasm checks passed. The lease had only seconds left and the shared
machine had 12 GB free, so it was released during the first additional
repository worker build. The PR job runs both worker modes.

## Nested String enums and small managed records

On Nimbus Linux ARM64, 9d02ae4 compiled 16 unmodified files of Visor
9472e05 as one VisorProtocol module, adding TaskItem and RelayReceipt.
At -Onone and -O a Swift client imported FTLS declarations and ran
against both whole and split FTLS objects. Separately, at each setting
swiftc compiled a single client object against the stock module.
Linking that object once with the stock implementation and again with
FTLS plus its runtime produced the same output. Neither link reused
implementation objects from the other compiler.

Both directions of the JSON exchange included nested enum values,
arrays, optionals and long Strings. Unknown case, wrong type and missing
key paths agreed. Reflection exposed the parent type and field names.
The following layout fields matched the stock value witness tables.

| Type | Size | Stride | Flags | Extra inhabitants |
| --- | ---: | ---: | ---: | ---: |
| TaskItem | 17 | 24 | 0x02010007 | 4096 |
| TaskItem.State | 1 | 1 | 0x00200000 | 253 |
| RelayReceipt | 40 | 40 | 0x02030007 | 4096 |
| RelayReceipt.Outcome | 1 | 1 | 0x00200000 | 252 |

A synthetic client tested direct String records of 17, 24 and 32 bytes,
a second nested enum with the same short type name, a custom raw
spelling and partial decoding failure. In each optimization mode the
tracked native String's reference count stayed at 1 after 2,000 failed
decode cycles and 2,000 collection and copy cycles. These included
inline Any buffers, boxed values, assignment, initialization and moves.
The [two-record example](Documentation/Applications.md#a-nested-enum-in-a-record)
printed `active read`.

Swift 6.4.2 lowered standalone Bool arguments to i1. Its unoptimized
branch tested bit zero and its optimized branch used tst with mask 1.
Its record initializer masked at both settings, while the setter stored
the low byte. FTLS now masks Bool inputs, including setters. A caller
supplied 2, 3, 254, 255, UInt.max and UInt.max minus 1 to a free function,
an enum method and a record initializer. An assembly caller passed the
same words to the setter. All returned or stored the expected low bit
in both modes. The permanent ABI check uses both UInt.max cases.

At 9d02ae4, `swift Tools/CI.swift` passed 123 compiler tests,
9 inventory tests, 30 differential tests, the default Bazel run and
both worker modes. Worker outputs agreed. The original 124 source
snapshots matched. Node ran 1,153 additional Wasm loop and tuple cases
in each of Fast and Compatible.

The isolated Visor Bazel worker and stock consumer matched the stock
output. The audit traced the interface to ImportedModels and matched
the 16 inputs in both action graph and manifest. The independent full
action passed exactly the 124 tracked paths to FTLS. It still fails at
AdminAuditEntry.swift line 8 on Codable before it can build or test
the app.

## Numeric records and SessionUsage

At 694449c on Nimbus Linux ARM64, FTLS compiled 17 original files from
Visor 9472e05 together. SessionUsage adds three Int64 counters and a
trailing optional Double. Its 33-byte payload has stride 40, flags
0x20007 and zero extra inhabitants in both implementations. An ARM64
Swift caller passes the Double payload as integer bits and a separate
nil tag. The initializer converts that to a floating-point argument
with a presence flag for the FTLS body. The result writes only one
byte at offset 32.

The official client matched the stock build at -Onone and -O for both
whole and split FTLS objects, including Int64.min and Int64.max, nil,
null, missing and invalid cost values. Each implementation decoded
JSON written by the other. The same consumer object compiled against
the stock module linked and ran with both providers. Signed zeros
compared and hashed equally, while NaN compared unequal to itself.

A separate test generated all 45 combinations of one through four
Int and Int64 fields with the last field optionally replaced by a
Double?. At each optimization level the stock executable, a relink
of its consumer object with FTLS, and a client importing FTLS's textual
interface produced identical output. The test compared sizes, strides,
JSON, equality, assignment, Any casts and hashed collections.

Repository CI passed 124 compiler tests, 9 inventory tests, 30
differential tests, default Bazel tests and both worker modes with
matching outputs. All 124 parser snapshots matched. Node ran an
additional 1,153 Wasm cases each in Fast and Compatible.

The isolated Visor Bazel client matched stock. Its graph and manifest
each contained the 17 original paths and the interface reached
ImportedModels. The full worker received exactly the 124 tracked paths
and still failed on AdminAuditEntry.swift line 8, before the app and
downstream tests.

## String identity and MCPSwitch

On Nimbus Linux ARM64, e7a8811 compiled MCPSwitch with the preceding
17 original sources from Visor 9472e05. The Swift client agreed with
stock at -Onone and -O using whole and split objects. One client object
compiled against the stock module at each setting ran unchanged against
both implementations. MCPSwitch matched size 17, stride 24, flags
0x2010007 and 4096 extra inhabitants.

Synthetic stored and computed String IDs exercised generic Identifiable
requirements, the ID type's Hashable witness, key paths, dynamic casts
from Any and JSON coding. Each of 2,000 iterations read IDs from three
types. The tracked String's reference count stayed at one in both modes
for the stock implementation, the relinked client and the Swift client
built from FTLS declarations. Version 9 records which ID to expose.

Repository CI passed 125 compiler tests, 9 inventory tests, 30
differential tests, default Bazel tests and both worker modes. Worker
outputs agreed. All 124 parser snapshots matched, and Node passed an
additional 1,153 Wasm cases each in Fast and Compatible.

The isolated Bazel client matched stock. Its graph and manifest matched
the 18 original inputs and the interface reached ImportedModels. The
full worker received exactly the 124 tracked paths and still stopped
at AdminAuditEntry.swift line 8. The app and its tests remain pending.

## Unicode scalar views and file-scoped parser types

At 50347b8 on Nimbus Linux ARM64, the native client exercised scalar
iteration, escaping, appending slices, enumerated matching, repeated
strings, radix formatting and Double parsing. Separate files can use
different private structs with the same name. Tests cover both file
orders and reject cross-file references. The original JSONValue.swift
now reaches its recursive array payload at line 13. The parser and
its file-private helper have yet to compile together.

In Node, Fast and Compatible checked every integer from -2 through
0x110002 as a candidate Unicode scalar, including the surrogate range.
Repository CI passed 127 compiler tests, 9 inventory tests, 32
differential tests, default Bazel tests and both worker modes with
matching outputs. The 124 parser snapshots matched. As in the preceding
run, the isolated 18-source Swift consumer, relinks and Bazel audit
passed. The full worker received all 124 original paths and still
stopped on AdminAuditEntry.swift before the app build and tests.

## Managed records with stack arguments

At e07dcbb on Nimbus Linux ARM64, FTLS compiled 20 original sources
from Visor 9472e05 including RunnerUpdate and SubagentInfo. Both have
size and stride 72, flags 0x2030007 and 4096 extra inhabitants. The
last argument splits across x7 and the stack. Swift stores an optional
String in two words. The initializer wrapper expands it to FTLS's
presence and payload lanes, then packs its owned result back into
Swift storage. Format 10 supports indirect managed layouts with up to
eight fields, a required first String, nonadjacent byte fields and
initializer parameters in field order. This still excludes mixed
Double layouts and records containing arrays.

The consumer tried every pairing of absent, empty and long Strings
in the last two fields. Both optimization settings agreed with stock
for whole and split objects, including a relink of the same stock
consumer object. An eight-String fixture with seven nullable fields
ran 2,000 cycles including mutation, erasure, hashing, coding and
failed decoding. Its tracked String finished at reference count one
with each provider and with a client importing the FTLS interface.

The isolated Bazel client matched stock. The graph and manifest
matched 20 original inputs and the interface reached ImportedModels.
The full worker received exactly the 124 tracked paths and failed on
AdminAuditEntry.swift line 8, ahead of the app build and tests. All
124 parser snapshots matched. Repository CI passed 127 compiler tests,
9 inventory tests, 32 differential tests, default Bazel and both
worker modes with matching outputs. Node repeated the full scalar
range check in Fast and Compatible.

## Recursive collections inside native functions

FTLS can now lower internal payload enums containing arrays and
String-keyed dictionaries of themselves. A collection holds immutable
runtime cells with a case tag and an active payload. This allows
recursive storage without recursively expanding the layout. It costs
a cell allocation per insertion. This private representation cannot
cross a public Swift signature. Export of these enums still fails.
Supported payloads here are Bool, Int, Double, String, self arrays
and String-keyed maps of self. Equality uses synthesized semantics.

On Nimbus Linux ARM64, 8f96bfe passed SwiftPM (128 compiler tests,
9 inventory tests, 32 differential tests), default Bazel and both
worker modes. The 124 parser snapshots and worker outputs matched.
Node passed the full Unicode scalar range in Fast and Compatible.
At -Onone and -O a client exercised recursive lookup, nested literal
construction, updates, copy-on-write and equality for 2,000 iterations.
Two cases had String payloads and distinct tags. The stock client
object ran against both implementations and a client imported the FTLS
declarations. The tracked String stayed at reference count one.

A diagnostic probe fed the original JSONValue.swift to the value
index and checked individual function bodies. 22 of 28 lowered to IR.
The probe excludes public ABI emission and does not establish that
JSONValue compiles as a module. The 20-file isolated Visor consumer,
stock relink and Bazel manifest and graph audit passed. The full worker
received all 124 tracked originals and still stopped at AdminAuditEntry
before the app build and tests.

## Local parser loops and recursive collection transforms

Local functions can now end with a guarded integer range loop and a
result. A failing guard can return from the local function and preserve
the enclosing parser's position. A literal while true without a break
can finish a non-void function. Recursive lists and String-keyed maps
support map to String arrays. Dictionary iteration snapshots keys
once. Double rounding and signed Int64 conversion cover the integer
formatting path.

On Nimbus Linux ARM64, 15b1233 passed SwiftPM (128 compiler tests,
9 inventory tests, 32 differential tests), Bazel and both worker
modes. The parser matched all 124 originals. Node checked all Unicode
scalars in Fast and Compatible. An additional guarded loop client on
4e2d99b matched stock over 20,020 inputs at -Onone and -O including
a stock object relinked against FTLS. CI now exercises the parser
position after failure and formatting recursive collections.

26 of 28 bodies from JSONValue.swift lowered to IR in isolation.
The two integer getters require an extension from another file.
Public recursive enum emission is still outstanding. The 20-file
stock client, relink, Bazel consumer and action audit passed. The full
worker saw all 124 original files and stopped on AdminAuditEntry.swift
at line 8 before the app build and tests.

## Fixed-width integer extension initializers

The Linux ARM64 runtime path accepts a public FixedWidthInteger
extension initializer with one labeled Double. FTLS lowers the
initializer's Swift body. The generic entry takes the caller's type
metadata and witness and writes the result through the indirect result
address. A boxed existential preserves the concrete type during
construction. Within FTLS, Int and Int64 can call this initializer.

On Nimbus, b7ffc2e passed repository CI (128 compiler, 9 inventory,
32 differential tests, Bazel and both worker modes). 514181f added
a permanent whole and split object test and passed the driver suite,
124 parser comparisons and Node's Fast and Compatible scalar checks.
For FixedWidthInteger+Whole.swift an official generic Swift client
checked 4,109 Double inputs on 12 integer types through 128 bits at
-Onone and -O, including NaNs, infinities and random bit patterns.
It ran against the stock object, relinked against FTLS and imported
the FTLS interface. It also called concrete Int and Int64 users.

The isolated Bazel client and graph audit now cover 21 original files.
Split objects, cross-reading and a stock client relink passed. With
the integer extension present all 29 bodies in that file and
JSONValue.swift checked and lowered to IR. Public recursive enum
export is separate. The full 124-source worker still stops at
AdminAuditEntry.swift line 8 before the Visor build and tests.

## Multi-payload enum storage on Linux ARM64

FTLS emits type metadata, reflection records, case symbols, value
witnesses and synthesized Equatable for a subset of public enums.
The supported layout has 3 to 16 cases, one empty, a String and a
Double or Int, with optional additional cases carrying those types,
Bool, an array of self or a String-keyed dictionary of self. The ABI
uses 16 payload bytes and a tag. Payload cases come first. Extra
inhabitants run down from 255, including the nil a generic iterator
writes for a concrete caller. The compiler uses native generic Swift
collections of the exported enum, with no per-element cell. Internal
enums outside this path still use the private cells.

On Nimbus Linux ARM64, b8d124d and 2a1051c passed repository CI,
both worker modes, all 124 parser comparisons, the 21-file Bazel audit
and Node's Fast and Compatible scalar checks. The driver suite passed
again with permanent native storage coverage at 6d95766. Stock clients
at -Onone and -O exercised 1,000 iterations of generic storage, nested
optionals, assignment, reflection and equality using stock, relinked
and FTLS interface builds. A second client exercised 2,000 updates
and lookups on native recursive collections, with the tracked String
at reference count one before and after. Relocations used the generic
helpers and none referenced the cell API.

Public methods and free functions returning these types are separate
work. The full Bazel worker still stopped at AdminAuditEntry.swift
line 8 after receiving all 124 originals. Visor has yet to build.

## Importing the JSON parser

The ARM64 Linux bridge now maps Swift's register triples to the active
payload and the compiler's scalar lanes. It supports borrowed String
and Int subscripts, selected getters, zero-argument methods and a free
String-to-optional-enum function. The declaration format advances to
13. Custom equality on public payload enums is rejected in both the
type declaration and extensions.

On Nimbus, FTLS compiled the original JSONValue.swift together with
FixedWidthInteger+Whole.swift. Swift clients parsed, edited, compared
and re-encoded nested trees at -Onone and -O, including a stock object
relinked against FTLS and a separate client importing its interface.
After 100 rounds the tracked String was back at one reference.
The parser matched stock on 194 prefixes including malformed numbers,
escapes and surrogate pairs. The corpus compares the original Swift
parser's behavior, including its handling of trailing input.

The isolated Visor consumer passed with 22 tracked originals in the
Bazel action graph and manifest. Whole and split FTLS objects, stock
relink, 124 parser comparisons and independent Node scalar tests
passed. The complete 124-source action stopped at AdminAuditEntry
line 8 before the app build. Repository CI passed on d014504, with
the extra custom equality tests on 80d280b.

## Codable records and recursive enum conversions

FTLS supports indirect records with required Double fields alongside
managed Strings, nested raw enum fields, getters returning a public
payload enum and failable initializers consuming one. This includes
conversions defined in a separate file. The private body borrows the
argument. The Swift initializer releases its owned argument on both
success and failure. Optional flatMap can now apply a String enum's
raw initializer directly.

On Nimbus Linux ARM64, c3c4822 passed SwiftPM (129 compiler tests,
9 inventory tests, 32 differential tests), Bazel and both worker
modes. All 124 original sources matched parser snapshots. Node checked
the scalar range in Fast and Compatible. The 32-source Visor client
passed at -Onone and -O with whole objects, split objects and a
stock consumer relinked with FTLS. The graph and worker manifest
matched the 32 tracked inputs. These add AdminAuditEntry and nine
original JSON extensions. Three of those extensions are internal.
The public clients exercise the six public extensions directly.

The separate AdminAuditEntry client checked encoding, decoding,
nested enum lookup, missing and invalid data, signed zero and NaN.
Its tracked String returned to one reference after 100 iterations.
The full worker received all 124 paths and advanced to AdminPlacement
line 10. The app and its dependent tests are still outstanding.

## Packed stored fields and larger indirect records

For managed records up to 14 fields, FTLS can lay out a byte field
immediately after an optional Double discriminator. Initializer
arguments and private scalar lanes have separate offsets from stored
fields. The Swift interface includes nil and nested case defaults.
The original smaller layouts still have their own shape encoding.

Nimbus Linux ARM64 verified 9ce4ef8 with SwiftPM, Bazel, both worker
modes, all 124 parser comparisons and independent Node scalar checks
in Fast and Compatible. The driver passed again with the Span test
on 9668044. AdminPlacement matched stock size and stride (136) and
all ten field offsets (0, 16, 32, 48, 64, 72, 81, 88, 104, 120).
The official Swift client ran at -Onone and -O. The 33-file Bazel
action and manifest matched the originals. The split object test
passed after adding the new output to the probe's file map. The full
worker still stops at AgentAccount line 3 before building Visor.

## Optional nested raw enum fields

A nested raw String enum with at most 255 cases has a spare byte
value for nil. FTLS now bridges that value to the private presence
lane in both directions and uses it in Codable and hashing. Direct
packed returns remain unsupported. A 26-byte test case that Swift
returns in four registers is rejected before emission.

Nimbus Linux ARM64 ran the 35 original files including UsageLimit
and its JSON extension on f4226ff. The official client passed with
whole objects, split objects and a stock object relinked at -Onone
and -O. It exercised both units and nil, mutation, Codable, equality
and hashing. The JSON extension is internal. Bazel's action and
worker manifest matched the same paths. SwiftPM, Bazel, both worker
modes, 124 parser comparisons and independent Node scalar checks
passed. The complete build still stopped at AgentAccount line 3.

## Native arrays in indirect records

FTLS exports an array of Strings or a supported Codable record as
one stored reference. Generic operations receive the element's Swift
metadata. The declaration can use an empty default. Array fields
participate in copying, destruction, reflection, Codable, equality
and hashing. Subscripts and appending records inside FTLS bodies are
separate work.

The emitter now uses four bits per field for every record. These
codes replace the small 16-bit shape with four-bit masks and the
extended byte masks. The runtime still reads those earlier encodings.
The interface validates the version determined by its features as
before. Existing compatible interfaces remain readable. Version 17
adds a list field. Rebuild new objects with the corresponding runtime.

Nimbus Linux ARM64 checked 818b59c with SwiftPM, Bazel, both worker
modes, 124 parser comparisons and Node scalar checks. The isolated
Bazel consumer and manifest covered 37 originals including AgentAccount
and AgentModel. Whole, split and relinked clients passed at -Onone and
-O. AgentAccount matched size and stride 40 and offsets 0, 16, 24, 32.
The full action stops on AgentCatalog line 3 before the app build.
On 7e2510b the SwiftPM tests and driver also checked a byte following
an array at offset 24, empty defaults, copy-on-write and a tracked
heap String's reference count across 32 iterations.

## Array projections and failable initializer references

The ARM64 backend can pass record lanes from the evaluation stack
to a generic runtime subscript or append helper. A read transfers
one owned copy. Append borrows the input and copies it into native
array storage. The new transforms cover mapping a String payload
constructor, projecting a record with a key path, and compacting
optional Strings and failable record initializers.

On Nimbus Linux ARM64, 68db039 passed SwiftPM (130 compiler tests),
Bazel and both worker modes. The 124-source parser comparison and
Node scalar checks passed. The official client passed at -Onone
and -O with whole, split and relinked providers. Bazel's isolated
consumer and manifest matched 39 originals. The additions are the
internal JSON extensions on AgentModel and AgentAccount. Separate
test entry points exercised these with 100 model round trips and
200 account round trips including skipped invalid array elements.
The full action still stops at AgentCatalog line 3. Visor and its
tests have yet to build against the complete provider.

## Custom case lists and single-value enum decoding

The ARM64 Linux runtime path lowers a custom CaseIterable getter,
a failable initializer taking a labeled String and a restricted
throwing decoder. The decoder must start by binding the String read
from a single-value container. The remaining Swift statements select
the enum value. The generic CaseIterable witness and the direct
getter return the same array, including its order and omissions.

The driver now tests a copy-on-write snapshot across record appends
and an eight-lane element that straddles argument registers and the
stack. FTLS rejects a record containing an array of itself because
the Swift symbol requires a different substitution for Self.

The source and tests at f5938ea passed the agent container checks
on Linux ARM64 with Swift 6.4 and Bazel 9.1.1. SwiftPM passed 131
compiler, 9 inventory and 32 differential tests. Both Bazel test
targets and both worker configurations passed with matching outputs.
Node checked the scalar range in Fast and Compatible. Both parsers
matched all 124 original files at Visor 9472e05e.

The direct compiler probe now covers 40 original files including
AgentKind.swift. Official clients checked legacy wire names, unknown
values, type mismatch errors and the restricted list of startable
agents. Whole and split objects and the stock client relink passed
at -Onone and -O. The full compilation still stops at AgentCatalog
line 3 before the Visor build and application tests.

## Importing route catalogs and choices from official Swift

FTLS can export a String-backed RawRepresentable record with matching
single-value coding, static stored values, and a two-field Hashable
record pairing an external enum with an optional String wrapper. The
compiler also lowers array searches, filtering, flatMap and concatenation
for the supported element types. These layouts and member signatures
are restricted. An arbitrary RawRepresentable or decoder body is still
outside this ABI.

On Linux ARM64, a clean Nimbus run at f81650c compiled 43 original
VisorProtocol files from Visor 9472e05e, adding AgentRoute,
AgentRouteCatalog and AgentChoice. The Bazel action inputs and worker
manifest agreed on all 43 paths. The official Swift client imported
the interface and matched stock behavior. With all 124 original paths
present, the worker stopped at AgentCatalog.swift line 3 on Codable.
Visor itself has yet to build and run against a full FTLS module.

The combined sources and tests at 5edceb9 on fe1ec07 passed the agent
container checks with Swift 6.4 and Bazel 9.1.1. SwiftPM passed 134
compiler, 9 inventory and 32 differential tests. Both Bazel test targets
passed and both worker modes produced matching outputs. The parsers
agreed on all 124 originals. Node checked every Unicode scalar in Fast
and Compatible. The 43-file direct and split builds passed cross-reading
and relinking the same stock client object at -Onone and -O.
The driver also checks a 256-case failable String initializer with known
and unknown inputs in both modes. Compiler tests reject a preceding
statement or a second throwing call in the restricted enum decoder.

## Managed fields in an indirect record

An indirect Linux ARM64 record can now have several arrays, including
repeated element types, plus one optional indirect child as its last
initializer parameter. The child uses a nonoptional array buffer as the
first spare word and fits with its parent in the packed layout. FTLS
checks the child layout against its declaration when loading a module.
An external enum field uses the enum's own coding witnesses. An inferred
array literal can take its element type from a supported record.

On Swift 6.4, source and tests at 81bc1bf passed 135 compiler tests and
9 inventory and 32 differential tests. Bazel 9.1.1 passed both targets
and both worker configurations with matching outputs. Both parsers
matched 124 original files. Independent Node execution covered every
Unicode scalar in Fast and Compatible. WireABI exercises copies, nested
mutation, optional payloads in arrays, hashes and legacy enum decoding.

A separate fixture embedded the original AgentKind, AgentAccount and
UsageLimit from Visor 9472e05e. At -Onone and -O the official client
imported the FTLS interface, then a client object compiled against
stock Swift ran unchanged with both providers. The checks included
nil, a plan and limits, a Double timestamp, and legacy wire names.

The verified Bazel subset remains 43 originals. The focused catalog
compilation now reaches the public by(_:) method at line 31. The
124-file compile stops during declaration indexing at AgentHello's
Codable conformance. A full application build and tests remain open.

## Catalogs, agent handshakes and proxy entries

On Linux ARM64 the source and tests at 8fe0b7d added five originals
from Visor 9472e05e. AgentCatalog and AgentHello each include their
JSON extension. AgentProxyEntryInfo includes its JSON initializer in
the same file. The compiler now supports a bounded set of methods on
indirect records with optional managed children, local functions with
one managed return expression, failable initializer references in
Optional.flatMap, and reordered parameters with a static Int default.
An array element can be reused as an optional child in the same Swift
initializer symbol.

Official Swift clients exercised all 48 originals in one object and
as split objects. JSON cross-reading, Set and Dictionary checks and
relinking the same stock client object passed at -Onone and -O.
The clients called the catalog methods with and without routes,
matched model aliases, copied account limits, read and overrode the
handshake version, and accessed an indirect record's id generically.
A separate initializer test combined an array of AgentAccount and an
optional AgentAccount and passed both client modes at both levels.

Swift 6.4 passed 136 compiler tests, 9 inventory and 32 differential
tests. Both parsers agreed on all 124 files. Bazel 9.1.1 passed both
test targets and the two worker configurations had matching outputs.
Node covered every Unicode scalar in Fast and Compatible.

A clean Nimbus run confirmed all 48 original paths in both the Bazel
action graph and the FTLS worker manifest, with the interface reaching
the official Swift consumer. The full worker also received exactly
124 original paths. On this revision it stopped at AgentQuestion.swift
line 5, which needs a nested Option record. The Visor build and tests
against the full module remain open.

## Nested records, optional collections and connection codes

On Linux ARM64, FTLS can export a public record nested in a record,
arrays of that type, multiple nested raw enums, optional Bool and Array
fields, and stored FoundationEssentials.Date values. The Date coding
witnesses respect the caller's encoder and decoder strategies. The getter
argument emitter now checks its fixed spill limit at the point of use.

Indirect records with String and array fields can expose String getters,
optional self results, an enum argument, and certain parsing and conversion
initializers. The object writer now keeps conversion and field initializer
entry points separate. A regression
test exercises both from a single importing client.

Local slices use owned strings and UTF-8 offsets. The public ABI for
Substring is outside this subset. A nonpublic static byte array formed
from a literal UTF-8 view can be rematerialized on each access. This
does not implement general lazy stored-property initialization.

A focused check against Visor 9472e05e used original Base64URL code and
test-only callers for its internal functions. Both providers agreed on
lengths 0 through 100, both alphabets, padding and malformed examples.
Official clients of ConnectionCode parsed each provider's output with
the other at -Onone and -O. The JSON object key order can differ.
An additional in-module test of ApprovalRequest's internal JSON helpers
checked that its empty questions list round-trips as nil.

Static Int64 values and direct integer records of up to four words
have Swift addressors backed by once-initialized storage. Direct
single-String records support a computed text getter and a failable
initializer taking a String. A focused client checked SSHKeyLink.

At 26c0d34 Swift 6.4 passed 137 compiler, 9 inventory and 32 differential
tests. The SwiftPM and Bazel drivers passed, including whole and split
WireABI runs. Both Bazel worker modes agreed. Both parsers matched all
124 sources. Node ran every Unicode scalar and invalid boundaries in
Fast and Compatible. The 69-file local client passed whole and split
checks, including relinking its stock object at -Onone and -O.

On a clean Nimbus lease, the Bazel worker manifest and action graph
matched exactly 69 original VisorProtocol paths. An official Swift
client imported the interface and matched stock results. The separate
whole-module action supplied all 124 original paths and stopped at
Envelope.swift line 14 on Codable. There is no complete VisorProtocol
module yet. The Visor build and application tests remain pending.

Review follow-up at 6c3201a keeps a slice's original UTF-8 offset
alongside its owned text. Four differential functions exercise indices
across dropFirst, slicing and repeated slicing with multibyte graphemes.
The compiler now rejects a nested record shadowing a module type or
Foundation Date in a stored field, names deeper than one parent, and
unsupported self conversions. All 138 compiler tests, the importing
client suite, Node scalar checks, and the focused ConnectionCode and
SSHKeyLink clients passed. The clean 69-file audit above was at 26c0d34.

### Wider records and 78 original VisorProtocol files

The ARM64 Linux backend now uses a table of field kinds and byte
offsets for managed records with more than 14 fields. Smaller shapes
keep the compact representation. Getter and JSON projection call frames
follow the actual lane count. The current bound is 128 internal lanes.
Arrays of table-backed records and embedding those records as stored
properties remain unsupported.

The nine additional originals since #73 are AdminAppName, StatusItem,
ResumableSession, SessionBackup and TurnWait, plus the latter four's
JSON extensions. They exercise nested plain enums, guarded compactMap,
an external enum's custom Decodable witness, and an optional instance
of another type's nested enum. The Swift client checks both unknown
and historic agent names, absent and present values, reflection,
mutation, equality and hashing.

With the implementation in 02cff96, the 78-file set from Visor 9472e05 passed whole and split
compilation and stock-client relinking at -Onone and -O. The original
client object uses the official compiler's module and links against
either provider. Direct imports use the FTLS Swift interface.

The optimized Swift 6.4.2 compiler crashed in SemanticARCOpts on the
nested closure used for interface version selection. Replacing it with
a loop fixed the worker build at f9ea5bd. With the pinned Visor archive
and a separate probe target, the local Bazel worker manifest and action
graph matched 78 originals and the official Swift client matched stock
output. The full VisorProtocol target's worker parameters matched all
124 original paths. That action still failed on Envelope.swift line 14
at Codable. The full app and application tests remain pending.

Swift 6.4.2 in the agent container passed 139 compiler, 9 inventory and
32 differential tests. The SwiftPM and Bazel drivers, both worker modes
and their output comparison passed. Parser comparison matched all 124
originals. Node ran all Unicode scalar values and invalid boundaries in
Fast and Compatible. The 73-field synthetic Swift client covers high
mask bits, spilled arguments, a far String getter, Int? and JSON
projection frames.

### Keyed decoding and inline optional records

FTLS recognizes a public Decodable initializer that reads every stored
variable in order from the matching CodingKey. It checks the decoder,
container, receiver, labels, destination, payload types, and each
fallback before replacing the initializer with keyed runtime calls.
The supported missing or null defaults are an empty String, an empty
array, and a named local raw enum case. A wrong type or unrecognized
raw value still throws. Other initializer bodies remain unsupported.

An optional stored record of one to three integer words uses a trailing
nil byte in Swift storage. Its direct Swift calling convention carries
the payload first. FTLS moves the presence lane before the payload at
the boundary. The 127-field limit now applies to both original source
and imported metadata. A regression accepts a 127-field record with 128
lanes and rejects 128 fields from both inputs.

TranscriptEntry, SessionContainer and their JSON extensions bring the
checked subset to 82 originals at Visor 9472e05. Whole and split objects
passed at -Onone and -O. The same client object compiled with stock
Swift also passed when linked against either provider. Tests covered
missing, null and malformed transcript fields, round trips through
JSONValue, and reading, replacing and modifying a nested ContainerSize.

The code at ca1b794 matches the Sources and Tests trees tested at
63cc9eb. Local SwiftPM and Bazel checks passed, including 141 compiler,
9 inventory and 32 differential tests, both driver suites, and the
worker output comparison. Both parsers matched 124 of 124 originals.
Node executed the Fast and Compatible Wasm scalar checks.

The pinned Visor archive's Bazel probe matched stock output. Its action
graph and worker manifest had exactly 82 original paths. The official
Swift consumer imported the emitted interface. A separate full request
matched all 124 paths and failed at Envelope.swift line 14 on Codable.
The complete module, Visor build and application tests remain pending.

### Nested endpoint storage and arrays of wide records

The ARM64 Linux ABI now accepts repeated stored records made up of
three to fourteen nonoptional Strings. Private calls borrow the fields
of each indirect argument. Swift accesses the original nominal types
through the interface, reflection, keyed coding and property accessors.
This covers the from and to fields of MailMessage and RelayMessage.
A wide array element's defining object now supplies its layout through
an accessor so a separate caller can read and append the element.

At 688cccb the 86-file client passed whole and split builds plus
relinking one unchanged Swift consumer object at -Onone and -O. The
four additions to the prior subset are MailMessage, RelayMessage and
their JSON extensions. The client checked independent mutation of the
endpoints, reflection, hashing, Swift Codable and relay JSON conversion.

At 41dff2a local SwiftPM and Bazel verification passed, including 142
compiler tests, 9 inventory tests, 32 differential tests, both drivers
and the worker output comparison. The parsers matched all 124 sources.
Node checked the Fast and Compatible Wasm scalar outputs. The official
Swift ABI client exercised one-, two- and three-word optional children
starting in x6 and x7, both present and absent, with a following stack
argument. It also read an array of 73-field records across objects.

The local Visor Bazel probe at 41dff2a reached the stock Swift client
with an exact 86-input action graph and worker manifest. Client results
matched stock Swift. The separate whole-module action matched 124 paths
at Visor 9472e05 and stopped on Envelope.swift line 14, Codable. General
nested records, full module compilation and app tests remain open.

A follow-up check puts a three-String record first, before a plain
String. Stock Swift stores the outer nil of the double optional at byte
8. Before the fix the unoptimized FTLS provider left that word at zero.
The witnesses now use the first nested String's object word. Both
optimization levels matched stock on this word, layout, generic optional
checks, array copies and dictionary lookups. The two paths calling
ftls1_record_finishOptional already require a nonoptional first String
through stringLayout or query result validation.

### String dictionaries and arrays of raw enums

The ARM64 Linux backend now preserves [String: String] and optional
[String: String] fields in managed records. Dictionary transformations
support the JSON projection and string extraction used by RunnerHello.
Arrays can also store raw enums with a custom allCases implementation.
The reference parser and native parser agree on transforms using key
paths and trailing closures. Unsupported dictionary key and value types
remain outside this record layout.

RunnerHello and RunnerHello+JSON brought the stock-client probe to 88
original files. Whole and split objects passed at -Onone and -O, as did
relinking the same Swift client object against either implementation.
The client checked empty and populated dictionaries, long Unicode keys,
reflection, equality, hashing, Codable, and filtering invalid values in
the JSON projection. The separate ABI driver also checked absent and
populated optional dictionaries.

At f1614d5 SwiftPM and Bazel passed locally with 143 compiler tests,
9 inventory tests, 32 differential tests, both native drivers and both
worker modes. The parsers agreed on 124 files and Node verified both
Wasm scalar modes. At Visor 9472e05 the local Bazel action graph and
worker manifest matched the 88 paths exactly. The official Swift client
matched stock output. The separate whole-module run matched all 124
paths and still diagnosed Envelope.swift at 14:25 on Codable. The full
Visor build and tests remain open.

### Static raw enum properties and key paths

ARM64 Linux raw String enums now publish a stored static String's
addressor, once-initialized storage, getter and descriptor. A computed
static [String] property can use the synthesized allCases, project
raw values and append a legacy spelling. Official Swift clients can
use a rawValue key path across object boundaries through the raw
property descriptor. Previously the linker reported a missing
rawValueSSvpMV when the client used that key path.

The 89-file test adds unmodified PushKind to the RunnerHello subset.
At 2e713c1 the whole and split builds matched stock at -Onone and -O,
including an unchanged stock consumer relinked with either provider.
The client checked the legacy waiting value, computed order, titles
and independent mutation. Local SwiftPM and Bazel checks passed with
143 compiler, 9 inventory and 32 differential tests, both drivers and
both worker modes. Node passed in Fast and Compatible modes, and both
parsers agreed on all 124 original files.

At 4e6a4ee, including the leading nested field fix, the local Visor
Bazel worker and action graph matched 89 inputs and the official Swift
client output matched stock. The separate all-source target matched 124
paths at 9472e05 and stopped at Envelope.swift line 14 on Codable.

### Envelope Codable and nested session records

The Linux ARM64 probe at Visor 9472e05 now uses 101 unchanged source
files. It adds TurnState and its JSON projection, AgentMessageMarkers,
TurnOrigin, SessionInfo with its notification and JSON extensions, both
migration models with their JSON extensions, and Envelope.swift. This
covers the Codable representation of Envelope. Its separate hand-written
wire codec in Envelope+JSON.swift remains outside this subset.

FTLS now lays out nested table-backed records by relative offsets, borrows
record arguments to methods and static factories, and handles multiple
optional enum tags with different nil discriminators. A keyed decoder can
skip transient fields, tolerate individual failed reads and supply literal
defaults. The private optional Boolean behind a public switch is recognized
only for the tested getter and setter pattern. Other setters still fail
with a diagnostic. The compiler accepts up to 500 internal lanes for a
managed record subject to the initializer frame limit.

In the 101-source comparison, official Swift imported the FTLS interface.
Whole-module and per-file objects matched stock output at -Onone and -O.
A single client object compiled against the stock module at each level
also linked and ran unchanged against both providers. SessionInfo had
size 930 and stride 936, MigrationOffer 1008 and 1008, and Envelope 2512
and 2512. All 43 static Envelope factory symbols and the defaultPort
getter matched stock. The client exchanged 13 envelopes in each direction
including a nested migration, notification controls, a transcript and an approval.
It checked a malformed offer, legacy session defaults, routed sessions,
pin omission, notification decisions, copying and mutation. Symbol
comparison covers more factories than the execution test.

At a92306c the local Bazel worker manifest and action graph matched the
101 input paths exactly. The official Swift client produced the same
output as stock. The separate full target received all 124 paths and
first diagnosed unsupported Codable on OwnerGitHubStanding.swift at 7:36.
The complete protocol library and Visor application tests are still open.

After moving read-write property handling into the shared lowering step,
local checks passed with 144 SwiftPM compiler tests, 9 inventory tests,
32 differential tests, both Bazel test targets, both driver builds and
the two worker modes. Both parsers agreed on all 124 files. Node ran the
Unicode scalar corpus in Fast and Compatible modes. These checks used
the Linux ARM64 agent container, with local scratch paths and four jobs.

## Envelope wire codec and turn precedence

At Visor 9472e05e48617c7c168b8e6fbebbc301bba9bd60 the subset reached
105 of 124 original Swift files. The four additions since 101 are
OwnerGitHubStanding, Envelope+JSON, TurnState+Precedence and CommandWords.
The source files were unchanged. The test used an isolated Bazel target
and an official Swift consumer on Linux ARM64.

The decoder needed a 33,568-byte frame before stack slot reuse. For large
nonleaf functions FTLS now reserves arguments and loop locals and reuses
other slots after their final access. The encoder uses two nonescaping
local procedures with a conditional dictionary write. Their bodies are
checked once and inserted at each call. These changes do not implement
general escaping captures.

The client checked login and nested migration wire round trips, invalid
input, the default REST body type, omitted values and an explicit false.
A migration comparison exposed an empty optional child whose trailing
tag was set but whose payload still contained an old case index. FTLS now
clears that payload. The client also compared 64 combinations of turn
state inputs and nine command comparisons including escapes and Unicode.
The tests compare decoded fields, without requiring a particular JSON
object key order.

At 6faacfd the 105-source client matched stock Swift for whole-module
and split objects at -Onone and -O. At each level a client object compiled
against stock also ran unchanged with the FTLS provider. The Bazel action
graph and worker manifest matched the 105 paths and the imported client
matched stock output. The full target supplied all 124 paths and stopped
at QueueEntry.swift:10:27 on the Codable conformance. Visor itself has
not yet been built or tested against a complete FTLS provider.

Local checks passed on Linux ARM64 with four jobs and isolated scratch
paths. SwiftPM ran 145 compiler tests, 9 inventory tests and 32 differential
tests. Both Bazel targets, both driver builds and both worker modes passed.
The parsers agreed on all 124 files. Node passed all Unicode scalar values
and invalid boundaries in Fast and Compatible modes.

## VisorProtocol on Linux ARM64, 115 of 124 originals

The isolated Bazel consumer now adds QueueEntry, RunnerClaim and their
JSON extensions, ClaudeCredential, SuperCompactStatus and its JSON
extension, SignInLink, SocketFileURL and ServerAddress. The source pin is
Visor 9472e05e48617c7c168b8e6fbebbc301bba9bd60.

At fca7d71 the action graph and worker manifest matched all 115 paths,
and official Swift imported the interface and ran the client with the
same output as stock. Whole and split FTLS objects passed at -Onone and
-O, including relinking the same stock-compiled client object against
each provider. Cases covered expiration and date coding, repeated enum
types, Unicode, malformed escapes, empty addresses and socket URLs.

The full target delivered all 124 inputs and stopped on SSHAddress's
static String. At aa55c94 concatenated literal initialization passed the
driver tests and the SSHAddress probe reached record conformance checking.
Nine files remain across SSHAddress, SharedFolder, SubSessionCommand,
ContainerStatus and the server controls. The full Visor build and tests
against FTLS are still pending.

At aa55c94 SwiftPM passed 145 compiler, 9 inventory and 32 differential
tests. Both Bazel targets, both driver builds and both worker modes passed.
The parsers agreed on all 124 files. Node checked all Unicode scalar values
and invalid boundaries in Fast and Compatible modes. The rebase onto
a346cfa preserved both tested trees byte for byte.

## VisorProtocol on Linux ARM64, 118 of 124 originals

Using the same Visor pin (9472e05e48617c7c168b8e6fbebbc301bba9bd60),
FTLS now also compiles SharedFolder, SubSessionCommand and SSHAddress.
The official Swift client exercised both constrained Array lookups,
including ties and parent traversal, command menus and absent payloads,
nested hops, Unicode substrings, port boundaries and socket escapes.

At 23f5da1 the client matched stock using whole and split FTLS objects
at -Onone and -O. At both levels a client object compiled against stock
also ran unchanged with the FTLS provider. At c6a045c the Bazel action
graph and worker manifest contained exactly the same 118 original files.
The imported client matched stock output.

The full target delivered 124 paths and stopped at ContainerStatus.swift
line 45 on the optional array of ClaudeAccountStatus. Six files remain
across ContainerStatus, ServerControls, ServerControlsChange and their
JSON extensions. Visor itself still awaits the complete module.

Local verification at c6a045c passed 145 compiler, 9 inventory and 32
differential tests, both Bazel targets, both drivers, both worker modes
and parser agreement on all 124 originals. Node passed every Unicode
scalar and the invalid boundaries in Fast and Compatible modes.

## VisorProtocol on Linux ARM64, 122 of 124 originals

At Visor 9472e05e48617c7c168b8e6fbebbc301bba9bd60, FTLS now compiles
ContainerStatus, ServerControls and both JSON extensions. A stock Swift
client exercised empty and populated route dictionaries, account and route
selection, nested settings, default arguments and JSON round trips.

At 04d2498 the client matched stock with whole and split objects at
-Onone and -O. At each level a client object compiled against stock
also ran unchanged with FTLS. The rebase onto c5ecf33 preserved the tree.
At 152fca8 the Bazel graph and worker manifest matched all 122 inputs,
and the imported client matched stock. The full action received all 124
paths and diagnosed the public json member in ServerControlsChange+JSON.swift.
ServerControlsChange and that extension remain before the Visor build.

At 90055d3 local verification passed 145 compiler, 9 inventory and 32
differential tests, both Bazel test targets, both drivers, both worker
modes and parser agreement on all 124 originals. Node checked every Unicode
scalar and invalid boundaries in Fast and Compatible modes.

## VisorProtocol on Linux ARM64, 124 of 124 originals

FTLS d1b8370 compiled every Swift file in VisorProtocol from Visor
9472e05e48617c7c168b8e6fbebbc301bba9bd60. ServerControlsChange and its
JSON extension were the last two. Their optional nested enum stores its
tag in spare bits of the recursive payload. This implementation checks
the supported layout before emitting its witnesses.

The Bazel action graph and worker manifest matched the 124 original paths
and traced the FTLS interface to VisorClient, with no second implementation.
Official Swift compiled the interface, FTLS runtime, dependencies and
remaining application. Both headless builds and both Linux test commands
exited zero. Each passed 54 feature-map tests driving the linked app and
5 client-proto tests. A first combined test invocation also selected
visor_client_tests, a macOS XCTest bundle unavailable on Linux. That
invocation exited nonzero during toolchain resolution for the Mac target.

### Busy machine, single runs

These observations describe resource use on a shared machine. They
cannot establish a compiler speedup. Each run started with a fresh archive
and Bazel output root, stock first, using --config=headless, --jobs=4,
--local_resources=memory=12000 and --disk_cache= --repo_contents_cache=.
The FTLS build also built its compiler and requested the worker manifest.

| Provider | Build wall s | Peak sampled RSS KiB | Protocol object bytes | Headless executable bytes |
| --- | ---: | ---: | ---: | ---: |
| Stock | 387.6 | 5,478,956 | 7,099,608 | 167,802,152 |
| FTLS | 432.8 | 5,592,516 | 4,458,792 | 168,277,456 |

Wall time covers the entire batch build including startup, excluding
tests. Peak RSS sums the Bazel process and its descendants about every
0.55 seconds. It can double count shared pages and miss short peaks.
Protocol totals cover 124 stock objects or one FTLS object, excluding
the separate runtime. These are fastbuild artifacts.
See [reproduction steps](Documentation/Applications.md#compiling-all-of-visorprotocol).

At both `-Onone` and `-O`, an official Swift client matched the stock provider
using whole and split FTLS objects. A consumer object compiled against
stock linked and ran unchanged against either provider. The client covered
absent fields, defaults, integer bounds, rejected input preserved as a
nested value, mutation and equality. The standalone linker warned about
an RWX segment for both stock and FTLS test executables. Swift warned
that FoundationEssentials lacks library evolution support. The result
covers Swift 6.4 on aarch64-unknown-linux-gnu at the pinned revision.

Local verification passed 146 compiler tests, 9 inventory tests, 32
differential tests, both Bazel targets and both drivers. Worker outputs
matched with timing disabled and enabled. Both parsers agreed on the
124 originals. Node passed all Unicode scalar values and invalid
boundaries in Fast and Compatible modes.

## Compiling Swift in a browser Worker

The [standalone browser check](Tools/BrowserWorker/README.md) at `fa68cab`
passed with Swift 6.4.2, the matching Isomer WASI SDK and headless
Chromium 161 on Linux ARM64. One Worker hosted FTLS for four edits
of `radius(Float, Float) -> Float`. In the page, calling the emitted
Wasm with 4 and 0.5 gave 4.5, then 5. An unknown local produced a Swift
diagnostic and the previous function still returned 5. Repairing the
source yielded 3.5. The browser needed no compiler service.

The test exercises trusted scalar input and fresh compilations. It
does not load the Playground SDK or replace the app's compiler. The page
owns the live function. Native code replacement, UI state, arbitrary
input isolation and load performance remain open. The wasm32 build
rejects native object emission.

Local checks passed 146 compiler, 9 inventory and 32 differential tests,
both drivers, both Bazel targets and both worker modes. Node passed the
Unicode scalar sweep and invalid boundaries in Fast and Compatible modes.

### Reproducible browser staging

At `b65b2b53` on Linux ARM64 with Swift 6.4.2 and its matching WASI
SDK, repeating the combined bridge compile and link changed bytes
10,149,709 through 10,149,724 of the stripped reactor (one-based).
The linker map placed them in the bridge object's 16-byte
`.swift_modhash` entry. Both compiler objects' entries matched.
Changing only the absolute bridge output path reproduced the difference.

The [Worker build](Tools/BrowserWorker/README.md#reproducing-a-staged-build)
now gives the bridge a separate compile step and relative output name.
With this change applied to the pinned sources, two clean git archives
at different roots passed the Chromium checks and produced identical
copies of all four files. Shaker independently reproduced the reactor
digest with the same inputs. This check covers the specified toolchain
and source revision. It makes no cross-version guarantee.

## VisorProtocol edit replay

At eebfcd6, the SwiftPM and Bazel builds of the replay tool both passed
all seven steps against the 124 originals at Visor 9472e05e. On Linux
ARM64, incremental and fresh FTLS requests matched byte for byte on
objects, interfaces, module metadata and manifests. An official Swift
client observed the body edit, both uses of the new default and the
changed field offset. Both requests rejected an invalid reference with
the same diagnostic and no outputs. Repair succeeded and restoring the
inputs reproduced every baseline artifact. The standalone client linker
again warned about an RWX segment.

Local checks passed 146 compiler, 9 inventory and 32 differential tests,
parser agreement on all 124 originals, both Bazel targets, both drivers
and both worker modes. Node checked all Unicode scalar values and invalid
boundaries in Fast and Compatible modes. The [untimed replay](Documentation/Applications.md#replaying-visorprotocol-edits)
exercises the persistent worker directly. The extent of reuse, Bazel
invalidation, application relinking and edit latency remain to be measured.

## VisorProtocol after the disk settings update

At FTLS `8f87be7`, the [whole-protocol overlay](Documentation/Applications.md)
uses Visor `e9b66cf2ae4278640605328dca39d8d7459c1d3e`. Its 123 original
Swift files include the new disk settings, Antigravity status and model
selection changes. The Bazel action graph and worker manifest agreed on
all 123 inputs. The FTLS interface reached VisorClient with no second
implementation. Official Swift built the runtime and the rest of the app.

On Linux ARM64, both clean headless builds passed all 54 feature-map and
5 client protocol tests. These were single correctness runs on a busy
machine. Build times and sampled sums of process RSS vary with other
work. They do not establish a speedup.

| Provider | Build (s) | Peak sampled RSS sum (KiB) | Protocol objects | Object bytes | App bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Official Swift | 394.32 | 5,241,160 | 123 | 7,122,440 | 167,760,960 |
| FTLS | 357.42 | 5,854,812 | 1 | 4,511,560 | 168,261,408 |

Whole and split FTLS objects matched the stock Swift client's output
at `-Onone` and `-O`. A client compiled against the stock module also
ran unchanged against either provider. Checks included both containers'
disk changes, defaults, invalid nested JSON, catalog construction and
longest matching model names with ties. All seven incremental replay
steps matched fresh requests, including rejection and recovery.

The standalone clients produced an RWX linker warning with both providers.
Swift warned that FoundationEssentials lacks library evolution support.
These checks cover this Linux toolchain and revision. Apple clients, the
server and long-term binary compatibility remain untested.

Local verification passed 146 compiler, 9 inventory and 32 differential
tests, both Bazel targets, both drivers and both worker modes. The native
and SwiftSyntax parsers agreed on all 123 originals. Node passed all
Unicode scalar values and invalid boundaries in Fast and Compatible modes.

## VisorProtocol compatibility across revisions

The 20 most recent first-parent changes to `libraries/visor_protocol/Sources`
through Visor `e9b66cf2` cover snapshots with 119 to 124 Swift files. On
Linux ARM64 I archived each complete source directory and compared it
to the Git tree. I compiled each unchanged snapshot in Compatible mode
with runtime support, then had official Swift 6.4 build a module from
the generated interface.

| FTLS revision | Compiled | Interface imported | Refused |
| --- | ---: | ---: | ---: |
| `3809ecf6` (#85) | 8 | 8 | 12 |
| `3c08ff2` | 20 | 20 | 0 |

All 12 refusals stopped at `ContainerStatus.runs(_:)`. An unrelated
check for a dictionary of arrays gated export of a one-String predicate
on a large record. Adding the routes field in Visor `3ce0272e` happened
to satisfy that check. A regression client now calls such a method
without a dictionary field. Unsupported public method signatures get
a diagnostic naming the method and its ABI limitation.

One shared failure affected twelve snapshots. FTLS was developed against
the end of this history, so these numbers cannot estimate how often new
edits will fail. The history check excludes app linking and execution.

Local checks passed 147 compiler, 9 inventory and 32 differential tests,
both drivers, both Bazel targets and both worker modes. Both parsers
matched the 123 sources at the pin. Node passed the Unicode scalar sweep
in Fast and Compatible modes. The Chromium Worker test also passed on
the proposed merge with `837e475`.

### Live scalar replacement in a browser

The Worker takes ordinary Swift and an optional versioned entry contract.
In Chromium, FTLS compiled the four-Float radius function from
`Tools/BrowserWorker/Radius.swift` and the host compared all 513 Float
samples bit for bit with the same function built by official Swift.
A source error, a changed signature and a fuel trap each left the active
version intact. The next valid edit replaced it. The test covers the
function and sample buffer. The scene, inspector and undo stack stay
with Shaker and are outside this test.

The stripped, size-optimized compiler reactor built with Swift 6.4.2
measured 9,821,319 bytes raw, 3,023,925 bytes with gzip level 9 and
2,057,881 bytes with Brotli quality 11. These sizes exclude JavaScript,
the application and its SDK. The metered radius guest was 100 bytes.
There are no startup or latency results here. Fuel limits function
entries and loop visits across an instance. Hosts still need independent
limits for compilation, memory, stack and time.

Local checks passed 150 compiler, 9 inventory and 32 differential tests,
both drivers, both Bazel targets and both worker modes. Both parsers
matched all 123 pinned VisorProtocol sources. Node passed the Unicode
scalar sweep in Fast and Compatible. The browser checks passed with
both debug and size-optimized compilers.

### Counter in a browser Worker

Tested the original generated `assets/Counter.swift` from Shaker with
its Isomer 0.82.1 SDK. The input includes the @main app, WindowGroup,
NavigationStack, View, @State property and button action. The official
Swift build and the FTLS build both displayed the same four labels and
changed the count from 0 to 1 on a real Chromium tap. The Worker
compiled the source in memory into an 853-byte metered Wasm module.
The optimized compiler measured 9,858,808 bytes raw, 3,038,727 bytes
with gzip level 9 and 2,066,471 bytes with Brotli quality 11.

Rendering used a separate prelinked SwiftUI host built once with
official Swift and the Shaker SDK. The host was 26,388,003 bytes raw.
These counts exclude the shell and JavaScript. The guest calls the
[versioned adapter](Tools/BrowserWorker/README.md#a-swiftui-screen)
and exports checked Int mutations. SwiftUI owns state, interpolation,
layout and controls. This subset supports one Int and a restricted
builder. It does not implement general SwiftUI ABI compatibility.

With the companion Shaker changes in a local copy of its cached site,
the page requested neither the stock compiler nor the compile server
or prebuilt templates. Ten taps reached 10. Replacing both label and
action kept 10 and the next tap reached 13. A broken edit left the
working action in place for 16. A repaired edit kept 16. Changing the
property, screen or project independently reset the state. The stock
page still requested its own Worker. No comparative timings were run.

Local checks passed 153 compiler, 9 inventory and 32 reference tests,
both drivers, both Bazel targets and both worker modes. Both parsers
matched the 123 pinned VisorProtocol sources. Node passed the Unicode
sweep in Fast and Compatible. Debug and optimized Chromium checks
passed the scalar and screen tests including checked overflow.

On the [Shaker 0.65.0 test site](https://github.com/AttilaTheFun/shaker/pull/157)
at 4087347, Chromium compiled and ran the original Counter with both
compilers. The site staged FTLS 87b01e8 from local sources. The
prelinked host and the stock tools from Shaker 0.63.1 used the same
Shaker 0.65.0 SDK with Isomer 0.82.1. The default path requested no
FTLS files. With `?compiler=ftls`, the first compile
loaded the compiler and the first run loaded the host. Removing the
option after a missing adapter restored the stock Worker on reload.

| Unique first-build assets | Gzip bytes |
| --- | ---: |
| FTLS compiler and scripts | 2,959,219 |
| Prelinked SwiftUI host | 6,829,748 |
| **FTLS total** | 9,788,967 |
| **Stock total** including compiler, linker, SDK bundle, manifest and scripts | 85,791,948 |

The check counted each requested compiler file once, using the existing
gzip files and `gzip -6 -n` for the rest. It excluded shared page assets,
headers and repeat requests. Startup and edit latency remain unmeasured.

### Mixed VisorServices implementations

At ef7a80b, the unmodified Visor e9b66cf sources built into the Linux
ARM64 headless client on Nimbus. The action and manifest audit found
123 FTLS VisorProtocol sources and four FTLS VisorServices sources.
Stock Swift compiled the remaining 16 service primaries and emitted
the complete VisorServices module. Both modules reached VisorClient.
The 168,220,528-byte executable contained all four initializers from
the 28,048-byte FTLS service object. All five client protocol tests
and all 54 feature map tests passed. A separate Swift client compared
the four value types with stock for copying, equality, hashing and
identity, including long strings.

Official Swift still reads the full services source list. Compiling
the whole module directly first stops at the labeled enum payload in
VisorDictationReadiness.swift at 7:30. Actor protocols and Error also
remain. These are correctness results. No build timings were taken.

SwiftPM passed 153 compiler, 10 inventory and 32 reference tests.
Both parsers matched all 123 pinned sources. Both drivers, both Bazel
targets, both worker modes and the Fast and Compatible Node Unicode
sweeps passed. See [the overlay instructions](Documentation/Applications.md).

### Float batches in the browser

At 6d7a8cf, rebased as 5c22bb4, Chromium compiled unchanged Radius.swift
in debug and optimized Workers. A single Wasm call returned all 513
stock Swift Float bit patterns. Tests covered full and empty buffers,
bad counts, signature mismatch, fuel exhaustion one unit short, edits
and recovery. A 255-byte guest with a 4,096-unit budget also matched
in Node. Three independently checked varying inputs against the scalar
export, matching geometry and three CPU camera masks byte for byte.
The [adapter](Tools/BrowserWorker/README.md#batch-an-ordinary-swift-function)
uses a fresh two-page memory per evaluation. There is no timing claim.

Before the rebase onto #90, SwiftPM passed 155 compiler, nine inventory
and 32 reference tests. Both parsers matched 123 pinned sources. Both
drivers, both Bazel targets, both worker modes and the independent Node
Unicode sweeps passed. The rebase left compiler and Worker sources unchanged.

### Choosing a material from a live snapshot

[FinishChoice.swift](Tools/BrowserWorker/FinishChoice.swift) is ordinary
Swift. A change to weight or weathering chooses a complete modifier
chain inside Wasm. The compiler checks both branches and folds a sequence
of immutable receiver bindings into each path. A guest still uses one
fixed page and spends one fuel unit per call. The result count covers
only the selected operations, including an empty chain.

In debug and optimized Chromium runs at a8cf7ab, replaying five
snapshots against Shaker b63af58 produced the same complete Nodes as
calling the function compiled by official Swift. Tests included both
thresholds, a return to the first inputs, a shorter result in reused
memory, a 64-operation path, fuel exhaustion and a nonfinite argument
in one branch. The two parsers agreed on Wasm bytes for an if expression,
a ternary and a chain split across bindings.

Shaker independently ran the Worker bundle from 57c119c in Studio
with Chromium and WebGPU. With the function named `finish` and weight
set to 2.65 kg, weathering 0.76 selected rusty steel at 1.72 kg. A
stray brace produced a diagnostic. Moving weathering back to 0.23
restored oak at 2.65 kg while the diagnostic stayed visible. The last
working function handled the change without recompilation.

The [Swift decoder](Tools/BrowserWorker/README.md#decoding-in-a-swift-host)
checked three buffers from a single Chromium instance. Native FTLS on
Linux ARM64 emitted exactly the Worker bytes for the same function.
A separate executable linked the original Swift sources with the five
Shaker modules without FTLS. The guest ran in Chromium. Device execution
and application state migration remain untested. Only a single outer
choice and a closed set of host methods are supported.

SwiftPM passed 163 compiler tests, 10 inventory tests and 33 reference
tests. Both parsers matched all 123 pinned VisorProtocol files. The
decoder checks include malformed headers and argument masks, nonfinite
Floats, truncated input, the sixth argument slot and ownership after
overwriting the guest buffer. Independent Node sweeps passed every
Unicode scalar and the invalid boundaries in Fast and Compatible modes.
Both drivers, the two Bazel test targets and both worker modes passed
at 7298a7a, with identical worker outputs across the two modes.

### Inspector snapshots in Wasm

At f3d351f, both debug and optimized Chromium Workers compiled
[FinishInputs.swift](Tools/BrowserWorker/FinishInputs.swift) once
and evaluated three weight and weathering snapshots. Replaying the
computed operations matched stock Swift on every complete Shaker Node
using the five b63af58 modules. Input checks covered missing fields,
wrong types, Float overflow and NaN. A nonfinite result failed before
publishing any operations. Returning to the first inputs reproduced the
initial output. The literal-only adapter and Counter still passed.

The host declares up to 16 ordered Float inputs. FTLS checks scalar
expressions in the parsed tree and emits them inline into the guest.
The editor retains the compiled module and instantiates it per update.
The guest cannot read the receiver's properties. Int arguments still
require literals. The [snapshot example](Tools/BrowserWorker/README.md#inspector-snapshots)
documents the replacement boundary.

Separately, Shaker verified the earlier literal-only chain in its
WebGPU editor. The shader, inspector and components changed. The host
rejected an invalid piece count. Undo restored the five calls and 91
meshes after impact. This editor check preceded the snapshot extension.

SwiftPM passed 158 compiler, 10 inventory and 32 reference tests.
Both parsers matched 123 pinned sources. Both drivers, both Bazel
targets, both worker modes and Node Unicode sweeps passed at f3d351f
before merging the unrelated VisorClient toolchain update.

### Ordered modifier operations

At c17e558 (identical tree to tested bacb8c1), debug and optimized
Chromium Workers compiled [Finish.swift](Tools/BrowserWorker/Finish.swift)
against a versioned host schema. Replaying the five operations with
Shaker b63af58 matched the complete Node returned by stock Swift on the
same source. The reference compiled ShakerGeometry, ShakerMaterials,
ShakerScene, Physics and Destruction with Swift 6. Editing the chain,
skipping default arguments, failed imports, invalid arguments, fuel
exhaustion and recovery were also tested in the browser.

The guest specializes one chain of literal arguments into a fixed
table. The host applies those methods and owns the scene. This does
not establish general protocol or generic support, editor undo or
state migration. See [scope and ABI](Tools/BrowserWorker/README.md#specialize-a-chain-of-value-returning-methods).

SwiftPM passed 157 compiler, 10 inventory and 32 reference tests.
Both parsers matched 123 pinned sources. Both drivers, both Bazel
targets, both worker modes and Node Unicode sweeps passed.

### VisorClient with package dependencies

In a disposable Visor 77c7f89 Linux ARM64 checkout, the mixed build
linked the 167,816,128-byte headless client. All five client protocol
tests and all 54 feature map tests passed. Only MODULE.bazel and three
BUILD files changed. The [overlay](Documentation/Applications.md#visorclient-with-package-dependencies)
preserves official Swift's Linux language mode for the client and
provides both the package plugins and the toolchain's Observation
macros. Each package import reaches both official Swift actions.

| Module | FTLS originals | Official primaries | Verified consumer |
| --- | ---: | ---: | --- |
| VisorProtocol | 123 | 0 | VisorClient |
| VisorServices | 4 | 16 | VisorClient |
| VisorClient | 5 | 64 | VisorUI |

The audit checked action inputs and worker manifests. The linked
client contained the initializers of DictatedText, SearchHit,
ServerIdentity and StartChoice and the VisorAppearance title getter.
The client FTLS object was 40,384 bytes. A separate stock caller
matched stock execution using the FTLS subset interface and using
the binary Swift module, including long strings, copying, hashing,
identity and enum behavior. The mixed application uses the full
binary Swift module. Official Swift still reads the FTLS originals.
That run kept MessageCache and VisorUI on official Swift. No timings were taken.

The original application check ran before rebasing on #92. Rebuilding
at 3edc555 yielded byte-identical objects for all three modules and a
byte-identical executable. SwiftPM passed 157 compiler, 10 inventory
and 32 reference tests. Both parsers matched 123 originals. Both
drivers, Bazel targets, worker modes and Node Unicode sweeps passed.

### MessageCache and the first VisorUI implementation

On Linux ARM64, the [combined overlay](Documentation/Applications.md#messagecache-and-visorui)
linked a 167,326,792-byte VisorHeadless binary from Visor 77c7f89.
All 136 FTLS inputs were original Swift files. The audit checked
per-module source ownership, ordered interface paths, mixed import
names, worker receipts and downstream module inputs. The five source
directories had no diffs.

| Module | FTLS originals | Official primaries | Verified consumer |
| --- | ---: | ---: | --- |
| VisorProtocol | 123 | 0 | VisorClient |
| VisorServices | 4 | 16 | VisorClient |
| MessageCache | 3 | 7 | VisorClient |
| VisorClient | 5 | 64 | VisorUI |
| VisorUI | 1 | 102 | VisorHeadless |

The three MessageCache inputs are SourceNode, SourceState and SyncState.
A Swift client linked against the FTLS object via both a textual and a
stock binary interface and matched an all-stock build. Coverage includes
optional keys, long strings, array storage, copying and mutation,
equality and reflection of `UInt64` with bit 63 set. Interface format
71 records nonoptional unsigned storage in managed values. Codable and
Hashable synthesis for that field are still unsupported.

VisorUI contributes SessionSelection, a Hashable pair of strings.
Format 72 preserves its implicit initializer's internal access. The
object contains a hidden four-byte initializer and the final executable
has the local symbol. The public interface omits it. A single official
Swift caller linked separately against the FTLS and stock objects and
agreed on mutation, reflection, equality, hashing and generic Set
membership with canonically equivalent Unicode strings.

With test result caching disabled, all 54 headless feature tests,
six MessageCache tests and five client protocol tests passed. The
linked app still uses stock Swift for every SwiftUI body and for
the complete binary modules of the four mixed targets. Importing a
module by name alone provides no callable API. No comparative timings
were collected.

### New VisorProtocol changes

For each subsequent first-parent commit touching the source directory,
record the first result on the existing compiler before adapting it.
Keep any refusal in the table after fixing it. Count an object and an
importable interface as a pass. The baseline below is excluded from the
next ten changes.

| Visor commit | FTLS revision | First result | Reason |
| --- | --- | --- | --- |
| `e9b66cf2` (baseline) | `3c08ff2` | Compiled | Object emitted and Swift imported the interface |
| `810c955a` | `2e1a57e` | Refused | Expected `)` at the label in `answers(tools: Int)` |
| `188f6fce` | `2e1a57e` | Refused | Same first error in AgentProxyEntryCheck.swift |
| `7518ea56` | `2e1a57e` | Refused | Same first error in AgentProxyEntryCheck.swift |
| `9087f9d6` | `9ebc821` | Refused | Expected a literal field default or explicit type in ServerControls.swift line 31 |

Visor main `b52285e7` has the same protocol sources as `9087f9d6`.
A probe with `c66384e` stopped on the internal instance method in
AgentModel.swift line 33, diagnosed as an unsupported public initializer.

### Labeled enum payloads

The native parser and SwiftSyntax adapter now preserve a single associated
value label per case. Constructors require the label. Patterns may omit
it. ARM64 Linux exports the label in the Swift interface and reflection
metadata. Interface version 73 also covers the two-case Int/String layout
and failable conversions between distinct supported payload enums.

After these changes, `810c955a` and `188f6fce` each compiled 124 unchanged
VisorProtocol sources with 380 declarations in the manifest. Swift imported
both generated interfaces. On `188f6fce`, a Swift client linked against the
FTLS object and runtime checked 500 rounds of AgentProxyEntryCheck including
missing fields, nil, heap strings, singular and plural text and Mirror's
`tools` label. All 1,500 output lines matched the stock build. This check
covers the module and client. The headless app still needs a linked rerun.

At `7518ea56` the first remaining error is the Hashable conformance on
ContainerImageAddress. Stock Swift type-checked all 126 files.

SwiftPM passed 165 tests and Reference passed 43. Both Bazel test targets
passed, including a cached toolchain result. A second Linux client checked
reordered payloads and reflection. Node ran 4,097 cases per profile in
Fast and Compatible. The system linker warned about an RWX load segment
for both stock and mixed VisorProtocol clients.

### Failable String initializers and computed record properties

Version 74 supports an indirect record of nonoptional strings whose
only public construction path is a failable String initializer. The
Swift interface omits a memberwise initializer. A static function taking
one String can return an optional String. Computed properties on supported
indirect records can return Self or an optional String.

A stock Swift client imported the FTLS interface on Linux ARM64, used the
three-field Hashable value as a dictionary key and exercised heap-backed
values, nil and getter results for 1,000 rounds. The linked driver test
also covers these entry points. At Visor `7518ea56` the module now reaches
`ServerControls.swift` line 31, where a stored property takes its type
from a call to another record's initializer. In isolation the address
parser still needs private Substring parameters.

SwiftPM passed 166 tests, Reference passed 43, and both Bazel targets
passed with the toolchain test cached. Node repeated the 4,097-case
Wasm checks under Fast and Compatible.

### Record defaults across source files

For `var labels = Labels()`, Fast and Compatible now resolve the field
type in its declaring context, giving a nested declaration precedence.
Explicit still requires the annotation. The default invokes the initializer
and supplies any default arguments. Linux ARM64 interface version 75
records a required embedded value whose default comes from a separate
top-level record. Its layout and protocol conformances are checked when
the interface is read.

A Swift client imported a two-file FTLS module with the parent file first.
Over 500 iterations it verified the child initializer's nonempty result,
heap-backed strings, copies, mutations, equality and reflection. A second
linked check exercised an enclosing record with a nested type that owns
the top-level value, as in ServerControls.Settings. Both
`7518ea56` and `9087f9d6` now reach the Substring argument of
`ContainerImageAddress.isRegistry`.
SwiftPM passed 167 tests and Reference passed 43. Both Bazel targets
passed, with a cached toolchain test. Node executed the Wasm checks in
both Fast and Compatible.

### Recursive stored defaults

For two top-level structs with inferred stored defaults that construct
one another, the compiler now prints the cycle, such as `A -> B -> A`.
Fast and Compatible refused both source orders in library tests and
through the CLI. The companion nonrecursive cross-file example still
compiled and exported its interface.

### Character ranges and Substring predicates

Internal functions can borrow Character and Substring parameters. String
and Substring support `dropFirst()` and predicates can use half-open or
closed Character ranges. The bounds and arguments are evaluated once
and comparison uses the Swift runtime's Unicode string order.

An ARM64 client checked both optimization modes against Swift, including
empty slices, combining marks, emoji, range edges and long strings. On
its own ContainerImageAddress now reaches a split element passed to a
Substring parameter. Split with an explicit omission flag currently
materializes strings, losing the original index. Full module probes reach
ServerControlsChange's JSON property at `7518ea56` and the new internal
AgentModel method at `9087f9d6`.

### Optional records alongside packed enum payloads

Linux ARM64 interface 76 permits one optional embedded record with a
compact layout in a record with packed enums. Its field starts as nil.
The equality witness and the concrete equality function now pass both
the payload type and the field metadata to the runtime. A getter and
a nonfailable initializer may convert to and from another payload enum.
A failable conversion still needs spare storage to represent nil.

A stock Swift client linked to the generated object and to a stock build
in separate runs. Across 500 iterations it exercised an optional record
between two packed fields, heap-backed strings, nested dictionaries and
arrays, mutation, copies, generic equality and concrete comparisons. The
two builds agreed on size 105, stride 112 and field offsets 40 and 88.
VisorProtocol at `7518ea56` now reaches the split result passed to
`isRegistry` in ContainerImageAddress.

### Substring indices through nested splits

For a literal scalar separator and an explicit `omittingEmptySubsequences`
flag, FTLS keeps the UTF-8 origin of each component alongside its storage.
A second split includes the parent slice's origin. Indexed reads, iteration
and predicate searches can carry an index back to the original text.
A named nonthrowing predicate can check every component after the first
without copying the suffix. This is an internal representation for these
operations. Exporting an arbitrary array of Substring still needs ABI work.

A Linux ARM64 Swift client imported the FTLS build of the unchanged
ContainerImageAddress file at Visor `7518ea56`. Its output matched the
stock build byte for byte for 2,223 inputs, including 90 accepted addresses.
Both links warned about an RWX segment. The linked String tests compared
nested splits and iteration with stock Swift in both optimization modes,
including empty components, emoji, combining marks and long fields.
The raw enum client also passed its multi-line label parser checks.

The full module at `7518ea56` reaches `user.utf8.count` in ContainerImageSetting.
At `9087f9d6`, the first failure is still the internal AgentModel method.

SwiftPM passed 169 tests and Reference passed 43. Both Bazel targets
ran and passed. Node ran 4,097 labeled Wasm cases in each of Fast and
Compatible.

The split client also checks the original text on each side of a
component's startIndex and endIndex, with both values of the omission
flag. Empty and multibyte components exercise the stored byte origin
and UTF-8 length. For closed and half-open Character ranges the client
checks equal and ordered variable bounds. Reversed bounds trapped with
SIGTRAP in child processes at both optimization levels. The final
local verification used separate code pages for host links. The
repository-wide linker change follows separately.

### Full-module blockers at Visor cc182ca2

**VisorHeadless test counts.** Earlier entries used Swift Testing's
run total as the number of passes. That total includes skipped tests.
The historical summaries establish the number reported and whether
the run succeeded. Only per-test results establish how many passed
and how many were skipped.

These are development results from the local integration branch at
`6c2fa1761de1768f03620ca67aa05f2fc6e8de38`, ahead of the split change.
With the VisorHeadless source and import lists at
`cc182ca200b8e286dafcb22c8ea0299ce5366224`, both stock and mixed
builds reported 95 tests with no failures and matched on 18 fixture
screens. The five FTLS objects cover 145 of the 339 application
Swift files, including all 126 VisorProtocol sources.
Official Swift still imports that
interface, compiles the remaining 194 files and emits the four mixed
modules. Those four modules account for 183 of the 194 stock inputs.

I tried each full module with FTLS and then added each stock primary
individually to its FTLS partition, keeping its imports. The table counts
files, with one first diagnostic per failed addition. Dependencies on
other stock files can affect these results.

| Module | FTLS | Stock | First stopped by @MainActor | First failure compiling the full module |
| --- | ---: | ---: | ---: | --- |
| VisorServices | 10 | 10 | 2 | Dictionary parameter in an async throwing HTTP extension |
| MessageCache | 3 | 7 | 0 | MemoryStorage class declaration |
| VisorClient | 5 | 64 | 15 | AccountAuthenticator conformance |
| VisorUI | 1 | 102 | 49 | Actor-isolated AccountSection view |

The @MainActor restriction stopped 66 of 183 first. In VisorUI, 42 of
these are View structs. In VisorClient, eight reach @Observable and
11 other files first fail at async signatures. SwiftSyntax found await
in 36 of 64 remaining VisorClient files. MessageCache also needs throwing
closures, imported TranscriptEntry layouts and multiline SQL literals.
Three VisorServices files reach protocol defaults. Two individual probes
emitted objects. VisorTextCleanup needs a stock client check. The
String+Trimmed getter still lacks the symbol required by Swift callers.
Neither probe changes the linked coverage.

After the split, separate writable Swift metadata from executable code
on Linux. Then start with non-UI classes in MessageCache. Check ARC
retain and release balance, deinitialization order, protocol witnesses
and actor isolation against stock Swift. Refuse weak and unowned
references and any isolation the compiler cannot enforce until supported.
Next implement async signatures and await, followed by @Observable,
opaque results and UI builders. Repeat the per-module counts after each
expansion and distinguish standalone emission from linked coverage.

### Separate writable data and executable code in Linux clients

The Linux ARM64 ABI warning corresponded to a real writable, executable
load segment. Swift 6.4 emitted writable .rodata containing conformance
descriptors in the stock Values object and the Swift-built runtime. The
default GNU ld.bfd 2.42 link combined this with code. The FTLS Values
object had read-only .rodata. Both original clients reproduced the
problem. The Bazel-built stock and mixed VisorHeadless apps already
separated writable and executable segments.

SwiftPM tools, tests and native client links request separate code
pages on Linux. The benchmark harness inspects ELF program headers
before running linked clients. It rejected the two original images and
accepted both relinked clients, both headless apps, the SwiftPM tools
and test products and the freestanding FTLS image. Independent readelf
checks agreed. The payload, String, whole and split record ABI checks
passed. See [Linux host links](Documentation/Linking.md#linux-host-links)
for applications using a separate final link.

### Embedded record metadata across shared libraries

The first PlacedMessage trial on the application branch exposed an
ARM64 relocation failure. We reproduced it here with the existing
BundlePair fixture by moving the pair into its own Swift file and
linking just that object into a shared library. GNU ld.bfd rejected
two R_AARCH64_PREL32 references to BundlePart metadata supplied by
the executable. The single-image links had resolved both locally.

Embedded records now use a relative reference to an image-local cell.
The dynamic linker resolves one absolute pointer per referenced type.
The runtime checks a marker in the last word of the field entry and
still accepts older direct references. Rebuild the runtime alongside
newly generated objects. Other field categories such as arrays of
records have separate metadata paths.

The standard Linux ARM64 check keeps both single-image clients and
adds the shared-library client. It copies, mutates, compares, hashes
and round-trips the pair through JSON. The executable loads libPair.so,
exports BundlePart metadata and passes the same assertions. Neither
image has text relocations or a writable executable load segment.

### Collections, wrapper fields and enum witnesses across shared libraries

Moving Inbox.o into the shared-library check exposed eight more
R_AARCH64_PREL32 failures on Linux ARM64. Batch? was already indirect.
The direct references were for [Batch], two [Meter] fields, two
Endpoint wrappers and the Channel and Kind enum witnesses.

The emitter now uses image-local cells for these metadata references
as well. They need the last word of each entry for other information,
so bit zero of the aligned relative offset marks indirection. The
runtime still reads direct offsets and the prior embedded-field marker.
Batch? and [Batch] share one cell. A client linked against this runtime
also passed with each of two earlier whole-module objects, from before
and after the embedded-field change.

The regular check now links BundlePair.o and Inbox.o into the same
library. The client exercises present and absent optionals, collection
mutation and copies, wrapper coding and enum migration. readelf found
one ABS64 relocation per referenced type and no TEXTREL or writable
executable load segment in either linked image.

### Check metadata references before the native client link

The Linux native harness inspects relocations and symbols on each
explicit object input before linking. A PREL32 reference to Swift
metadata must have a definition in the same object. Testing against
the preserved inputs caught the earlier BundlePair.o and Inbox.o
failures. The earlier whole-module object and all three rebuilt objects
passed. SwiftPM passed 169 tests, Reference passed 43, both Bazel
targets passed and Node checked 4,097 inputs twice.

### Internal record calls and optional search results

Linux ARM64 now compiles internal instance methods on supported public
records, including calls from another file. The methods remain outside
the public interface. Optional map and flatMap can call a static method
qualified by its owner. If the right side of `??` has no type hint, its
checked result can determine whether to keep the optional tag. The right
side runs only on the nil path.

A stock Swift client called an internal method through a public function
in another file. It exercised first match, second match and both missing
with a single object and separate objects. Both links passed. In-memory
tests verified the emitted API and rejection of private and fileprivate
calls across files under Fast and Compatible. SwiftPM passed 170 tests,
Reference passed 43, both Bazel targets passed and Node checked 4,097
inputs per mode.
The full module at Visor `b52285e7` now reaches the String range search
in AgentCatalog.swift line 88.

### Model search and container image settings

The native and SwiftSyntax parsers lower labeled prefix and index predicates.
String and Substring searches walk Character boundaries in predicate order,
including backward searches for the last matching index. Bounded slices
carry their UTF-8 origins. UTF-8 count reads the view without allocating
a byte array. The runtime uses Foundation for components and range searches,
including searches inside a multi-scalar grapheme.

On Linux ARM64 the Compatible driver emitted a single object and importable
interface for all 126 VisorProtocol inputs at `7518ea56`, `9087f9d6` and
`b52285e7`. The last manifest lists 398 declarations. At `b52285e7` a stock
Swift client ran with the FTLS object and again with the stock module.
All 2,057 lines matched, including model aliases, version suffixes, missing
models, image trimming, user byte limits, certificate counts and JSON
round trips. Six unchanged XCTest cases from ModelFallbackTests,
ServerAddressTests and VersionTitleTests passed with both modules.
The original links warned about RWX. Repeating the client checks
with separate code segments at -Onone and -O produced the same output.
None of those four executables or either XCTest client had a writable
executable segment. These checks do not cover the headless app.

SwiftPM passed 170 tests, Reference passed 43 and both Bazel test
targets ran and passed. Node executed 4,097 cases per profile in Fast
and Compatible. The linked String fixture matched stock Swift with
and without optimization.
The owned String temporary on the left of `??` and an early return
in the fallback passed LeakSanitizer on hits and misses at both
optimization levels. A separate control detected a 7,654-byte leak.

### Foundation search visibility

Swift 6.4 and 6.4.2 on Linux ARM64 rejected String and Substring
`range(of:)` with no Foundation import and accepted both with an import
in another source of the same module. AgentCatalog.swift relies on this
visibility. FTLS now checks for a module-wide Foundation import for
those methods and String `components(separatedBy:)`. An explicit
FoundationEssentials import alone can provide components in stock
Swift. FTLS still requires Foundation for this API.

Tests remove and restore the only import in an incremental session
and compare the object after recovery. The native and SwiftSyntax
paths agree. SwiftPM passed 171 tests twice, Reference passed 44
and both Bazel targets passed. Node checked 4,097 inputs per mode.
All three 126-file protocol revisions above compiled and imported.
The client at `b52285e7` matched all 2,057 lines at -Onone and -O.

### VisorHeadless with 126 VisorProtocol inputs

The [combined overlay](Documentation/Applications.md#messagecache-and-visorui)
accepts Visor `9087f9d6393a58445e96975a73317c3e080135f8` alongside
the earlier pin. Both configurations used the same Linux ARM64 archive.
For the mixed run the overlay's Swift methods replaced MODULE.bazel
and five BUILD files in that archive. The application, tests and five
libraries' Swift sources matched the archive after the build.

| Module | FTLS files | Explicit declarations in manifest | Global text symbols in object |
| --- | ---: | ---: | ---: |
| VisorProtocol | 126 | 398 | 2,875 |
| VisorServices | 4 | 4 | 42 |
| MessageCache | 3 | 3 | 37 |
| VisorClient | 5 | 6 | 68 |
| VisorUI | 1 | 0 | 12 |

The mixed executable defined all 411 manifest symbols. A separate
`nm` check found every global text symbol from each FTLS object in
the executable. These include synthesized accessors, witnesses and
ABI entry points. For example, SessionSelection contributes 12 such
symbols even though its source declares no explicit functions. Stock
and mixed binaries necessarily share many Swift symbol names. Of the
3,034 text symbols counted across the objects, 490 were absent from
the stock executable. These counts do not measure executed bodies.

Both executables launched with `fixture=snapshot`. One driver listing
per named fixture in the feature-map test sources produced 18 nonempty
screens in each configuration. All 18 pairs matched as JSON objects.
No performance comparisons were run.

Bazel's link arguments contained all five FTLS objects. The inputs of
the five FTLS actions matched their worker manifests. The source paths
from those actions, the four stock primary lists and four stock compile
actions partitioned the 339 distinct stock paths without overlap. FTLS
compiled 139, leaving 200 to stock Swift. Official Swift still emitted
the four mixed modules, reading all 202 of their inputs, and imported
the FTLS VisorProtocol interface to produce a binary Swift module.

| Module | Stock Swift implementations |
| --- | ---: |
| VisorServices | 16 |
| MessageCache | 7 |
| VisorClient | 64 |
| VisorUI | 102 |
| VisorHeadless | 4 |
| VisorSpeechModels | 5 |
| VisorCamera | 1 |
| VisorPasteboard | 1 |

Both uncached runs passed. The totals include client protocol (5),
MessageCache (6), feature map (54) and chat (30). Separately,
at `b52285e7`, 126 individual FTLS protocol objects linked against the
same Swift client as the single object. The interface and all 2,057
lines still matched. These checks cover this Linux configuration only.

### Error witnesses for VisorServices

FTLS now emits Linux ARM64 protocol witnesses for the default Swift
Error accessors on supported public records. A record with one String
field can also conform to CustomStringConvertible using that field
or a public computed description in the same source. Single unlabeled
String initializers use the Swift scalar parameter mangling. These
features use interface format 77. Custom Error accessors are rejected.

At Visor `9087f9d6`, VisorDictationRefused initially stopped at the
Error inheritance clause. Its unchanged source now produces an object
and an interface that Swift imports. A stock client threw and caught
1,000 errors, checked generic and erased descriptions and casts, and
bridged to NSError. The same client object linked against either
provider gave identical output. Recompiling against the FTLS interface
also matched. After rebasing, both interfaces and both providers
were crossed at -Onone and -O. All eight clients produced identical
1,000-line results within each optimization level. All linked with
BFD and separate code pages and passed the load segment check.

The native and SwiftSyntax parsers produced identical object bytes.
The linked ABI suite exercised stored and computed descriptions in
whole and split builds. The throw sites were compiled by stock Swift.
SwiftPM passed 172 tests plus 45 reference tests. Both Bazel test
targets passed uncached and Node ran 4,097 cases in each profile.
This check does not change the headless application's file counts.

### Reusing a standalone Wasm instance in Shaker

The browser Worker accepts `fuelPerCall: true`. The Swift API exposes
`Configuration(wasmFuel: 512, wasmFuelPerCall: true)`. Only exports
enter the refill wrappers. Internal calls and loops share the remaining
budget. A subsequent host call can recover after a trap. The mode
rejects imports and leaves cumulative metering as the default. The
compiler reactor now declares a 128 MiB maximum for its linear memory.
The host must still cap input sizes, calls, returned data and elapsed
time, and discard a failed Worker.

At Shaker `d683b8d`, Chromium compiled the unchanged Slalom source to
6,313 bytes with refill wrappers and 6,107 bytes with the usual meter.
The two versions agreed over 1,200 frames and 187,200 draw results
including end markers. Both reached 20 gates. The first version used one
instance and the second a new instance per frame. The reused instance
trapped on a loop with no progress and then handled a valid call.
The guest had zero imports. This was a correctness comparison.

The public parent `8dda9905` ran the generated Shaker Counter template
at `ee9aee5` through the trusted live view adapter. Its 853-byte module
updated state from 0 to 1. Of ten templates built with the original
sample rules, six stopped at an unsupported import, two at a non-Int
state initializer, and Game2048 at preferredColorScheme. The trusted
adapter imports view operations. Shared projects need a separate bounded,
import-free interface.

SwiftPM passed 174 compiler tests and 45 reference tests. Both uncached
Bazel tests passed. Node checked 4,097 cases per profile. Chromium
checked cumulative and per-call fuel, recursion, loops, record returns,
invalid edits, recovery, live controls, batches and modifiers. The
linked compiler memory section carries a maximum of 2,048 Wasm pages.

### Checked Wasm conversions for Slalom arithmetic

The expression `Float(Int32(x / period))` previously failed at the inner
conversion with "expected integer argument". For Wasm, Float and Double
now convert directly to signed and unsigned 32-bit and 64-bit integers.
Conversion truncates toward zero and traps for nonfinite values and
out-of-range results. Narrower destination types remain unsupported here.
The ARM64 path is unchanged.

Chromium checked all eight fixed-width combinations, signed lower limits,
fractional inputs, out-of-range values, NaN, infinities and recovery.
Node matched 2,049 signed inputs for the quotient expression. Unmodified
Slalom still matched the fresh-instance baseline for 1,200 frames.
SwiftPM passed 175 compiler and 45 reference tests. Both uncached Bazel
tests, 4,097 Node cases per profile and native ABI checks passed.

### Six VisorServices files in the Linux overlay

VisorDictationReadiness and VisorDictationRefused now join the four
existing FTLS primaries at Visor `9087f9d6`. Comparing all six generated
Bazel files showed only these two additions to the VisorServices list.
Stock Swift still compiles 14 primaries and reads all 20 sources for
the importable module.

The first probe of VisorDictationReadiness rejected its enum. Swift
uses one physical tag at byte 16 for both empty cases. A zero-based
index in the low word distinguishes them. The ABI conversion keeps
metadata ordinals separate from the physical tags, including in arrays,
dictionaries, direct calls and value witnesses. Interfaces with shared
empty tags use format 78.

At both -Onone and -O, Swift clients importing the stock module and
the FTLS interface matched the stock result for all four cases. The
value witness probe compared 1,532 extra inhabitant round trips across
four capacities, including the boundary at 253. Whole and split objects
also covered three interleaved empty cases with recursive collections.

The mixed object provided all 50 of its global text symbols to the
linked client. The two clients matched stock for 1,000 error cases and
100 readiness output lines. SwiftPM passed 176 compiler tests and 45
reference tests. Both uncached Bazel tests and 4,097 Node cases in
each profile passed.

The Linux ARM64 headless audit at the same pin found 141 FTLS and
198 stock implementations covering all 339 original paths exactly once.
The four mixed modules still need stock Swift to read all 202 sources
for module emission. Stock Swift also imports the FTLS VisorProtocol
interface. Five FTLS objects and 198 stock objects appeared once each
in the link. All 413 explicit manifest symbols and all 3,042 global
text symbols counted across the FTLS objects were present. Neither
executable had a writable executable load segment.

The new mixed run and the saved stock run each reported 95 tests
with no failures.
I launched both executables again. Seventeen of 18 initial JSON screens
matched. The first model-refused listing differed only by the transient
“Waiting for approval” label behind the sheet. Twenty more launches
per build reproduced both variants on both builds. The label was
absent once on stock and four times on mixed. After the delayed model
sheet opened, the two complete listings matched, including the reason
the model was refused.

### Shared Wasm screens with typed state

The shared screen compiler emits a bounded v2 plan and scalar button
actions. It accepts up to 32 Int and Bool state slots. The host owns
the values. Each action targets one slot. The trusted v1 preview still
uses its existing imports.

At Shaker `ee9aee5`, the Worker compiled the original generated Counter
source into a 445-byte guest with zero imports. Its 240-byte plan
contained 17 operations. Chromium ran two taps in the same instance,
returning 1 then 2. Official Swift 6.4.2 compiled Counter,
Game2048 and LivingTypography to Wasm objects with the Isomer SDK.
With FTLS the other nine templates still stop
at unsupported imports (six), state initializers (two, including
LivingTypography's Reflow.Document) and the preferredColorScheme
modifier in Game2048's WindowGroup.

In the browser test, moving a Bool before an Int preserved both values.
The edited action updated the intended property. A renamed property or
screen started at its initializer. A conflicting type and a failed
compile left the installed values and actions usable. These are Worker
and host fixture checks. Application rendering, event delivery and the
verifier for shared projects belong to Shaker.

Separate Chromium probes accepted plans of exactly 65,536 bytes and
1,024 operations. Exceeding either limit by one produced a diagnostic.
A 32-slot view exported 64 working actions. A 65th was rejected.
After an Int overflow trap the same instance handled a valid tap.
SwiftPM passed 178 compiler and 45 reference tests. Both uncached
Bazel tests, native ABI checks and 4,097 Node inputs each in Fast
and Compatible passed.

### Guest-rendered Wasm snapshots

The [FTV3 contract](Documentation/SharedViews.md) separates typed
property descriptors from a guest-rendered snapshot. The Swift API
is `Compiler.snapshotView()`. The Worker option is `sharedView:3`.
The trusted preview and FTV2 exports keep their previous contracts.
FTV2 rejects conditional string interpolation with a regression test.

The first emitter handles Bool conditions and their negations, Int
interpolation, conditional literal text, ZStack, constant frame and
padding dimensions, foreground RGBA and a light or dark screen request.
A branch emits explicit boundaries around its selected children. The
guest reads host-owned state and proposes a mask and new values for
one or more independent assignments. Publication still requires host
validation of every write and the replacement snapshot.

At Shaker `ee9aee5`, native FTLS and the Chromium Worker produced
identical Wasm for the original Counter (1,272 bytes), a two-property
screen (1,140 bytes) and a layout variant (1,561 bytes). Each ran 16
taps and then trapped at Int overflow. Official Swift 6.4.2 compiled
the same sources to Wasm objects with the Isomer SDK. Browser tests
covered both branch arms, high-bit masks, 32 properties, 64 actions,
stable button IDs after a title edit and rejection of a 65th action.
A fuel trap during the second write left the current state unchanged.
A separate verifier fixture rejected an invalid Bool, an undeclared
write and a duplicate ID on redraw without committing either value.

This stage emits no input cells. Cross-slot calculations, shapes,
collections and animation remain open. Screen compilation rechecks
the plan and action bodies on each edit. No timing runs were made.

Of the ten unchanged templates at this pin, Counter runs. Game2048
now passes the color scheme request and stops at the View extension
on line 19. LivingTypography still stops at Reflow.Document. Six
templates reach an unsupported import and FloatingMenu needs another
state initializer. SwiftPM passed 181 compiler tests and 45 reference
tests. Both uncached Bazel tests, Linux ARM64 ABI checks and 4,097
Node cases each in Fast and Compatible passed.

### Conditional screen regression coverage

The Chromium test runs the emitted Wasm with all four combinations
of two Bool slots. An if without else has both markers with no
children in its second arm. An else-if emits a nested conditional in
the second arm. For an inner conditional in each arm, all four leaves
have distinct IDs. Inserting a sibling into each leaf's arm in turn
leaves the other three leaf IDs, branch sites and trailing text stable.
Each frame is checked for matching opener and closing IDs and the
exact sequence of selected children.

The ordinary function parser also parses `if flag` and `while x` with
builder closures enabled. In both modes the condition is a reference
and the following block contains the expected return. The test accesses
the parser through Swift's testable import of FTLSCore.

SwiftPM passed 182 compiler and 45 reference tests. Both uncached
Bazel tests, the browser suite, ARM64 ABI checks and 4,097 Node inputs
each in Fast and Compatible passed. Official Swift also compiled
the three branch patterns against the Isomer Wasm SDK.

### FTV3.1 View extensions and filled shapes

The snapshot compiler accepts parameterless `@ViewBuilder` methods in
`extension View` that apply a supported title display mode or default
scroll anchor. An Apple availability guard needs a wildcard and a
`self` fallback. On Wasm the wildcard selects the modifier. Filled
rectangles, rounded rectangles, circles, capsules and ellipses share
the same constant RGBA validation as backgrounds. The
[contract](Documentation/SharedViews.md) requires minor 1 only when
the compiled plan uses one of the five new operations.

Chromium checked hidden and visible arms, exact channel bits, radius,
shape and fill IDs and modifier order. The Worker and native compiler
produced identical Wasm for two examples and three 3.0 screens.
Counter, Probe and Layout were byte-identical to their 3.0 builds.
Official Swift compiled the two new examples to
Wasm objects against the Isomer SDK. SwiftPM passed 184 compiler and
45 reference tests. Both uncached Bazel tests, Linux ARM64 ABI checks
and 4,097 Node inputs each in Fast and Compatible passed.

The unchanged Game2048 template now passes both View extensions and
stops at the Direction enum on line 46. Counter still runs. The other
eight templates remain unsupported. The checks cover compiler output
and guest execution. The Shaker host still needs to validate and render
the new operations.

### Bounded record iteration in FTV3.2

A shared screen can render one host-supplied array of Identifiable
records. The guest resolves Int field interpolation and Bool branches
inside a ForEach. A node's identity combines its structural site with
all 32 bits of the item's key. The [contract](Documentation/SharedViews.md)
defines the record descriptor and the two fixed banks. The compiler
counts one copy of every loop and bounds the number of copies that
fit. Before writing, the guest checks that count, field values and
key uniqueness. A failed check traps without truncating the result.

Chromium tested empty and full lists, inserting, removing and reordering
items, repeated keys, malformed cells and stable IDs throughout the row.
Separate fixtures passed at 31 rows and trapped at 32 on the 1,024-record
and 49,152-byte limits. Every byte, including the previous snapshot,
survived each rejection. The two three-row arrangements each produced
a 793-byte snapshot. A separate guest used the second property and
second field for the array and its key, two loop sites and a button.
The button wrote only the two scalar slots, returning mask 5.

Official Swift compiled both screens against the Isomer Wasm SDK.
Native FTLS and the Worker agreed byte for byte on the tile guest
and five previous examples. SwiftPM passed 185 compiler and 45 reference
tests. Both uncached Bazel tests, Linux ARM64 ABI and segment checks,
and 4,097 Node cases each in Fast and Compatible passed.

Game2048 now parses Direction, Tile and the empty array. Its first
failure is the dragOffset initializer `CGSize.zero` on line 69.
Counter remains the only complete template of the ten. The new array
is read-only. Filtering, tile mutation, gestures and animations remain
open. No performance runs were made.

### CGSize state and signed offsets in FTV3.3

A shared screen can read width and height from a CGSize initialized
to zero. Both remain binary64 values in Wasm. The guest emits resolved
offsets and checks size values, candidate equality and unused height
cells before drawing or acting. Actions in minor 3 defer every scalar
store until all replacements have been computed. The
[contract](Documentation/SharedViews.md) specifies rejection of all
NaNs and infinities, with independent input vectors and rollback rules.

DragProbe compiled to a 2,064-byte guest. A size of (−12.75, 6.125)
produced offsets (−12.75, 6.125) and (6.125, −2.5) in a 358-byte
snapshot. The button proposed writes to slots 0 and 2 only. Chromium
checked both signed limits, signed zero, a failed second mutation and
dirty padding through slot 31. Invalid inputs trapped without changing
a byte of memory. A separate test combined a size with 32 keyed rows.
Official Swift compiled both screens to Wasm objects against Isomer.

Native and Worker output matched on seven examples, including the
unchanged bytes of six older guests. SwiftPM passed 186 compiler and
45 reference tests. Both uncached Bazel tests, Linux ARM64 ABI and
segment checks, Chromium and 4,097 Node cases each in Fast and
Compatible passed.

Game2048 now accepts the dragOffset declaration. Its next unsupported
declaration is dragHorizontal, an optional Bool on line 71. Sizes
remain read-only. Viewport inputs and collection writes are next.
No performance runs were made.

### Viewport geometry in FTV3.4

The host supplies width and height in logical points to a single root
GeometryReader. The guest resolves frame and offset arguments from
those inputs. Its final frame aligns content to the top leading corner.
The [contract](Documentation/SharedViews.md) covers the private Wasm
validator introduced in 3.3, zero-size initialization and the host's
limit on resize redraws.

The 2,068-byte viewport guest rendered a 446-byte frame at zero size.
After a tap it retained the updated value and every node ID through
portrait, landscape and zero again. Chromium tested the same behavior,
one zero dimension, fractional points, the maximum, rejection of
nonfinite and out-of-range proposals, and function types by minor.
Official Swift compiled the probe against the Isomer SDK. The Worker
and native FTLS produced identical bytes on eight screens with all
seven earlier guests unchanged.

SwiftPM passed 187 compiler and 45 reference tests. Both uncached
Bazel tests, Linux ARM64 ABI and segment checks, and 4,097 Node cases
each in Fast and Compatible passed. Game2048 still stops at the
optional Bool on line 71. Nested readers, local layout calculations
and collection writes remain open. No performance runs were made.

### Staged collection replacement in FTV3.5

The guest can replace a bounded array with a literal list of records
or clear it. All fallible scalar updates and fuel checks precede
candidate stores. The [contract](Documentation/SharedViews.md)
requires independent host validation after the action returns and a
successful redraw before publishing. State reads in record literals,
append, filter removal and individual field changes remain unsupported.

Standings produced 238 bytes initially, 933 after Start with IDs 7,
3 and 9, 710 after Final with 9 and 7, then 238 after Reset. Chromium
checked identity across reorder, zeroed rows after shrinking from 32
to one, reset twice, a late overflow and low fuel in both update orders.
A guest that changed rows at unchanged count while returning only the
scalar bit was refused. A separate verifier rejected duplicate keys,
a count of 33, stale tail bytes and a height write. A second probe
combined negative keys, default fields, enum tags, viewport inputs
and a size slot. Official Swift compiled both probes against Isomer.

The Worker matched native FTLS on nine screens. All eight earlier
guests retained identical bytes. SwiftPM passed 188 compiler and 45
reference tests, both uncached Bazel tests passed, and Linux ARM64
ABI and segment checks and 4,097 Node cases per profile passed.
Game2048 still stops at its optional Bool on line 71. No timings.

## Optional Bool state in shared screens

The first 3.6 screen adapter change keeps nil, false and true distinct
in initial state, conditional rendering and staged tap writes. Other
[3.6 assignments](Documentation/SharedViews.md#minor-6-state-and-rendering)
remain disabled. This change adds no general-purpose optional lowering.

Official Swift compiled AxisProbe against Isomer for wasm32. Native FTLS
and the browser Worker emitted the same 2,902 bytes. The guest returned
489, 517, 449 and 489 bytes through nil, true, false and nil. Chromium
checked both Bool fallbacks, nil tests, stable buttons, count changes,
invalid tags, mismatched banks and fuel exhaustion in both update orders.
An independent Node check rehydrated each result in a new instance.
The previous nine probes retained byte identity.

SwiftPM passed 189 compiler and 45 reference tests. Both uncached Bazel
tests, Linux ARM64 ABI and segment checks and 4,097 Node cases per
profile passed. Game2048 advances from the optional Bool at line 71
to the optional Direction at line 74. No timings.

## Optional enum, set and size updates in shared screens

The 3.6 screen adapter now accepts a named optional enum, one bounded
Set<Int> and writes to CGSize. One bit covers both size dimensions.
The guest validates both banks, searches in signed order, checks
capacity and completes all fallible scalar work before any stores.
The host still validates the entire proposed state before publication.

GestureProbe used a 4,364-byte guest. Chromium checked a negative
fractional width and positive height, two inserts of the same value,
a duplicate at capacity, refusal of a 33rd distinct member with all
memory unchanged, low fuel and host refusal of duplicate and unordered
candidates. An independent Node probe checked every insertion position
and duplicate for counts 0...32, including signed Int boundary values.

A separate host test preserved frames through a property reorder
and refused a different enum case order. Another guest combined a
set insertion with a shorter record vector and kept the size and both
optional states intact. Stock Swift compiled all four probes against
Isomer for wasm32. Native FTLS and Chromium matched across eleven
probes including all ten previous guests.

SwiftPM passed 190 compiler and 45 reference tests. Both uncached
Bazel tests, Linux ARM64 ABI and segment checks and 4,097 independent
Node cases per profile passed. Game2048 now reaches its stored CGFloat
at line 80. Computed assignments, local collections, optional binding
and switches in the screen's helpers remain ahead. No timings.

## Stored defaults in general Swift memberwise initializers

The shared checker and both code generators accept omitted scalar
and optional defaults. Immutable properties with stored values stay
fixed. Optional variables default to nil while optional constants
without an initializer still require an argument. The checker validates
literals in the declaring file even when a caller overrides them.
Extension initializers also use the stored defaults.

The integer correctness suite compares a plain Swift struct and helper
against stock Swift for 4,097 inputs on Wasm and Linux ARM64 with
optimization disabled and enabled. Three standalone probes also matched
stock Swift for 4,097 inputs each in Fast and Compatible on both targets.
They covered integer defaults, optional dimensions with fractional
values, and nested records with getters and repeated method calls.
Changing a default in a second file invalidated the previous caller on
both targets. SwiftPM passed 193 compiler and 45 reference tests. Both
uncached Bazel tests and ARM64 ABI and segment checks passed.

These are ordinary Swift functions. Connecting stored inputs and helper
calls to view composition remains separate. The screen adapter still
stops at the stored CGFloat on line 80 of Game2048. No timings.

## Typed calls into shared view composition

The FTV3 screen adapter uses the ordinary Swift parameter parser,
stored-field layout, memberwise argument rules and default checker.
It expands computed views, methods and child views at the call site.
The guest reads state, viewport inputs and the current row on each
redraw. No new record, state type or import is needed.

Stock Swift 6.4 and 6.4.2 compiled both exact files from
`memberwiseStoredDefaults` with `swiftc -c` on Linux ARM64 in the
default, Swift 5 and Swift 6 modes. Explicitly passing the private
`inset` from the other file failed in both language modes on 6.4.

Stock Swift compiled PanelScreen and RowScreen against Isomer for
wasm32. PanelScreen previously stopped on its computed property at
line 18. It now uses a 3,505-byte guest. Its frame changes from 948
to 896 bytes after Next. Chromium checked repeated child IDs, verbatim
String inputs, viewport widths, state and edits. RowScreen uses a
2,579-byte guest. Its frame grows from 125 to 815 bytes after Play.
It passes a record through a helper, captures an Int from the screen
and preserves the keyed IDs after the rows swap. An independent Node
test checked both fixtures. Another stock-compiled probe verified
independent width and height defaults.

SwiftPM passed 194 compiler and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparison on ARM64 and Wasm at both optimization levels passed.
All thirteen native and Worker probes matched byte for byte, including
the eleven earlier guests. Game2048 still stops on the stored CGFloat
at line 80. Helper actions, computed geometry and general arithmetic
in view inputs remain unsupported. No timings.

## Computed dimensions in shared views

The snapshot compiler accepts stored CGFloat literals and immutable
layout bindings in a root GeometryReader or view helper. It binds the
available inputs, checks arithmetic with the ordinary value checker
and embeds the existing Wasm instruction encoder's output in the
renderer. Only the selected records check the final dimension bounds.
Frames and offsets use the existing wire format. There are no new
imports, state slots or host operations.

On the same 432-line Game2048 source, the parser previously stopped at
the stored CGFloat on line 80. It now reaches the drag closure on line
136 and rejects its parameter. This is parser progress only. The full
body still needs nested geometry, dynamic rows, gesture handling and
game logic.

Stock Swift 6.4.2 compiled LayoutProbe against Isomer for wasm32.
Its board and tile expressions use the same calculations as Game2048.
A separate stock Swift oracle supplied 262 proposals and expected
results. Node checked the FTLS guest's frame sizes, signed offsets,
taps and stable IDs across all proposals. Chromium checked the zero,
portrait, landscape, fractional and maximum sizes, signed Int
conversion, inactive branches, and refusal of invalid dimensions
without changing either state bank.

SwiftPM passed 197 compiler tests and 45 reference tests. Both Bazel
tests passed with test caching disabled. ARM64 ABI and segment checks
passed, as did the stock Swift integer comparison on ARM64 and Wasm
at both optimization levels. Both Worker builds passed Chromium.
All 14 native and Worker probes produced identical guest bytes,
including the 2,454-byte layout guest. No timings.

## Full-viewport reader over a solid color

A root ZStack may have one unmodified solid color followed directly by
one GeometryReader. The compiler gives both layers the same proposal,
including zero, and emits a centered frame for the backdrop and a
top-leading frame for the reader content. It rejects unproven proposals
including extra siblings and intervening padding. An RGB or stored
color, Color.white, Color.black or Color.clear as a view uses the
existing rectangle and fill operations. There is no safe-area operation.

With stock Swift 6.4.2, StackProbe compiles against Isomer for wasm32.
The previous compiler rejected its stored color as a view at line 14.
The 2,798-byte FTLS guest matches the board and tile arithmetic from
the stock Swift oracle over 262 proposals. Node checks both outer
frames, offsets, stable IDs and taps. A reader parameter named Color
shadowed the type in a separate probe. Stock Swift and FTLS both
reject Color.white there at line 19.

Game2048 still stops at the drag closure on line 136. In particular,
the stored background in that source also calls ignoresSafeArea,
which is still unsupported.

Both Chromium modes, all 199 compiler and 45 reference tests and both
uncached Bazel tests passed. ARM64 ABI and segment checks and the
integer comparisons against stock Swift on ARM64 and Wasm passed.
All 15 screen guests matched byte for byte across the native compiler
and Worker. No timings.

## Named trailing closures on view members

The view parser recognizes a single parameter followed by the keyword
`in` in a member's trailing closure, including after a call with
arguments. It preserves each receiver, parameter and statement block.
A statement at the start of a parameterless closure stays in the body.

Stock Swift 6.4.2 compiled TranslationProbe and an onChange(of:)
variant against Isomer for wasm32. Previously FTLS stopped at the
first `sample in`. It now parses both drag callbacks but refuses
the first unsupported member at its name before lowering the screen.
Six compiler cases check exact source positions and rejection followed
by a valid edit. Chromium checks for diagnostics and no guest bytes.

Unchanged Game2048 now parses through both callbacks. Its first error
moved from line 136 to line 170, column 63. The view helper parser
expects `some View` at the CGFloat result of `origin(_:_:)`.
This is syntax coverage only. No gesture dispatch or new event binding
is enabled.

SwiftPM passed 203 compiler and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks, and the stock Swift integer
comparisons on ARM64 and Wasm passed. Both Chromium Worker modes
matched 513 Swift samples each. All 15 screen guests matched byte for
byte across native FTLS and the Worker. The direct and stacked reader
probes each matched 262 stock layouts. No timings.

## Scalar layout methods

FTV3 screen methods returning `CGFloat` now supply dimensions in
bindings, frames, offsets and helper arguments. Typed arguments bind
in caller scope. Each body sees its parameters and screen members.
Expansion is bounded to 32 active calls and 1024 calls overall, even
for methods that only forward a literal. There are no new records,
imports or host inputs.

Stock Swift 6.4.2 compiled OriginProbe and all three shorthand callback
fixtures against Isomer for wasm32. FTLS refused the callbacks before
this change. Tests now pin the diagnostic locations for tap, appearance
and the enclosing drag gesture using `$0.translation`. A later valid
edit still compiles.

The probe calls the same `origin(_:_:)` as Game2048 lines 170–172 with
an Int state value and again with a literal. The guest matched 262
stock Swift layouts, including signed offsets, taps and stable IDs.
Unchanged Game2048 moves from 170:63 to 242:30, where `resetGame()`
has no result arrow. This is the first parse error. Per-row arithmetic,
mutable tile geometry and gesture dispatch remain unsupported.

SwiftPM passed 206 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 16 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Per-row layout in FTV3

ForEach can pass the current row's Int fields to scalar layout
methods and convert them directly to CGFloat. The renderer loads each
required field after validating the collection and entering the loop.
Layout instructions for other loops and for the outer frame stay
separate. The guest shares one local and instruction budget. No new
host operations, imports or wire version are required.

The two stock Swift 6.4.2 fixtures compile against Isomer for wasm32.
Before this change TilePositions failed at 32:23 when converting the
index passed from a tile. It now places rectangles using the same
origin calculation as Game2048. Node checked 786 frames across 262
proposals with three rows, reordered rows and empty data. Duplicate
keys trapped before writes. The two-loop test also covers 32 rows,
negative coordinates, a frame between loops and matching IDs after
reordering.

The probe uses immutable local positions. The game's mutable positions,
entry direction and drag adjustment remain separate work. Unchanged
Game2048 still stops at 242:30 while parsing `resetGame()`.

SwiftPM passed 207 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 17 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Tile entry geometry

Screen methods with an explicit return now support local CGFloat
variables and assignments. A switch over an optional enum field can
adjust dimensions, with one arm per case and one for nil. Updates use
fresh Wasm locals, so an earlier copy retains its value. Switches share
the row's instruction and local budgets. The host interface is unchanged.

TileEntry includes Game2048 lines 176–186 unchanged. Stock Swift 6.4.2
compiled it against Isomer for wasm32 with warnings for width and height
because the probe stops before the stretch adjustments. FTLS previously
stopped at 36:13 on the first variable. Node checked all four directions
and nil across 3,930 frames, including reorders, empty rows and negative
positions. The second fixture checks copying a position before changing
it, two updates in one arm and rejection of an invalid tag.

The full template still stops at 242:30 while parsing `resetGame()`.
Conditional drag geometry and movement by set membership are separate
work. No action method or event dispatch was enabled.

SwiftPM passed 208 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 18 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

A further staged Chromium check first uses a state input in a row
and repeats the calculation after the loop. The outer frame width
matched for empty, populated and empty redraws with changing inputs.

## Conditional tile geometry

A layout method can unwrap optional enum state and branch on Bool
values or membership of a row's Int field in a bounded set. Each arm
receives its own local bindings. Updated dimensions pass to the next
statement, while a missing else preserves the incoming values. Sizes
can be read in calculations. A signed size used as a frame dimension
gets the same nonnegative check as any other computed frame.

TilePreview uses Game2048 lines 176–205 unchanged with a rectangle
in place of the styled face. It previously stopped at 50:9 on the
optional binding. Stock Swift 6.4.2 compiled it against Isomer for
wasm32. Node compared both offsets and both dimensions bit for bit
against Swift for 7,500 combinations of viewports, directions, signed
translations, entry tags, IDs and merge flags. The guest preserved
both banks and stable IDs.

This exercises host-supplied state. The unchanged template still stops
at 242:30 on `resetGame()`. Styles, filtered rows, movement rules,
events and animation remain separate work.

SwiftPM passed 209 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 19 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Computed child colors

Child views can use a computed Color property for a shape fill, text
foreground or background. The getter switches on a stored Int input.
Cases use distinct signed literals and a required default. All color
channels are validated during compilation. The renderer computes four
channels in Wasm locals without changing host records or IDs.

TilePalette uses Game2048's tileColor getter unchanged. The old parser
expected the child view to end at 39:5. Stock Swift 6.4.2 compiled both
fixtures against Isomer for Wasm. Node matched 80 RGBA tuples bit for
bit against a stock Swift oracle using the same getter and a plain
RGB value type. This covers all ten named values, signed endpoints,
fallback colors, empty and full collections, and stable row IDs.

The fixture omits the adaptive font and conditional foreground. The
unchanged game still stops at 242:30 while parsing `resetGame()`.

SwiftPM passed 210 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 20 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Conditional text styles

A reduced board now compiles Game2048's entire TileFace unchanged.
Previously the system font stopped at 86:49 and the foreground without
that font stopped at 86:45. The guest selects the size and channels
from signed Int comparisons. It validates both arms at compile time
and rejects nesting beyond eight tests. Font weight and system font
use the agreed 3.6 records 40 and 41. Color selection alone requires
no new minor.

Stock Swift 6.4.2 compiled the two boards and the score fixture against
Isomer for Wasm. Node checked 7,500 frames per board against Swift
geometry and fill results, plus expected text color, font size where
present and stable IDs. Chromium checked both sides of 4, 128 and
1024, signed endpoints, size limits, rejected edits and the version
of an empty row loop with a font.

The complete game still stops at 242:30 on `resetGame()`. The fixtures
use host-supplied state. They do not handle drag events or play moves.

SwiftPM passed 211 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 23 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Literal ranges in shared views

The reduced board first stopped at 31:45 on the range form of
ForEach. FTLS now lays out the original 16 empty cells before the
moving tiles. It expands at most 32 signed keys, folds constant
division and remainder at helper calls, and assigns each key a
separate set of child positions. This uses existing wire records.

Stock Swift 6.4.2 compiled Grid and Cells against Isomer for Wasm.
Node checked the 16 cells in 7,500 frames, including the size,
offset, fill and distinct IDs, alongside the Swift geometry and
style comparisons for the moving tile. The filtered loop fixture
still stops at 30:54. Game2048 still stops at 242:30 on the action
method. No drag events or moves were run.

SwiftPM passed 212 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 25 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Complementary filters over keyed rows

The reduced board first stopped at 30:54 on the first filtered loop.
The shared view adapter now checks an adjacent pair of complementary
Bool filters and lowers their identical body once. Both Wasm scans
use the same row and descendant IDs. Full-bank validation precedes
filtering. Each scan costs fuel for every visit, while each row counts
once against the output limit. No new reader operations are required.

Stock Swift 6.4.2 compiled the partition, combined grid and two-pair
fixtures against Isomer for Wasm. Node checked 7,500 frames with the
grid and moving tile. The 32-row overlap test checked loser-first
order, 96 stable IDs, reversed input, both empty partitions, duplicate
rejection and recovery. The two-pair test checks separate namespaces
and rejects invalid Bool fields before output changes.

The combined board uses supplied state. The full game still stops at
242:30 on `resetGame()`. No action methods, drag dispatch or animation
were added.

The initial debug Worker hit Chromium's call stack limit in the existing composition test. I moved row lowering and modifier dispatch out of the recursive view emitter in a separate commit, keeping the same depth limits and Worker memory settings.

SwiftPM passed 213 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 28 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Checked array mutations in standalone Swift

FTLS compiles array copies, append, whole-element replacement and
indexed scalar field updates on ARM64 and Wasm. The limit is 32 Int
values or plain records of up to eight scalar fields. This changes
neither the native Swift ABI nor the shared screen protocol.

The first diagnostics on the unchanged files were identical before
and after this change. CLI runs used Fast mode on both targets.

| Input | First diagnostic |
| --- | --- |
| Visor `07bfb63cb9b7`, AgentServerConnection.swift | 13:1, expected `func` at `@MainActor` |
| Shaker `ee9aee5`, Game2048.swift | 6:1, expected `func` at `@main` |
| Same Game2048.swift through the shared screen compiler | 242:30, expected `->` at the body of `resetGame()` |

The standalone tests exercise the mutations used at Visor lines 329
and 942 and Game2048 lines 279 and 289–291. Compiling the full files
still needs the enclosing app and class declarations, actor and
observation attributes, and predicates capturing IDs and coordinates.

Stock Swift 6.4.2 ran the same six functions on Linux ARM64 and WASI.
FTLS ran them on both targets with optimization off and on. All 73
valid cases matched, including empty arrays, copies changed after
sharing and a record array copied through a function. Eight invalid
indices trapped before stdout on all six builds. Both 33rd append
cases succeeded on stock Swift and trapped before stdout on FTLS.

SwiftPM passed 214 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 28 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Captured array predicates in standalone Swift

ARM64 and Wasm now support `firstIndex(where:)`, `filter` and
`removeAll(where:)` on the bounded arrays above. A local predicate
can read a changed ID and record its visits. The compiler rejects
escaping functions, writes to the array under iteration and overlapping
reads during removal. Two former mutable capture refusals now compile.
A stock comparison checks that a shadowing variable wins and updates
are visible.

The comparisons exercise the search and removal patterns at
AgentServerConnection.swift lines 329, 941 and 1458 and the filter
and coordinate search at Game2048.swift lines 263 and 278. The
standalone probes use integer IDs and plain records. Neither complete
file advances past its first diagnostic in the table above. No
additional Visor body or module is counted.

Stock Swift 6.4.2 on Linux ARM64 and WASI and FTLS on both targets
with optimization off and on matched all 2,378 outputs. The checks
cover 396 predicate cases over lengths 0 through 32, 1,980 coordinate
queries and two assignment cases. The test changes the captured ID
before calling the predicate, checks visit order, counts calls and
records a digest of the surviving IDs in order. Cases cover early exit, empty arrays,
alternating matches, all matches and no matches. The assignment cases
cover `a[s.i] = s.bump()` and `a[i] += f()` where `f` reads `a`.

SwiftPM passed 216 compiler tests and 45 reference tests. Both uncached
Bazel tests, ARM64 ABI and segment checks and the stock Swift integer
comparisons on ARM64 and Wasm passed. Each Chromium mode matched
513 Swift samples. All 28 screen guests matched byte for byte between
native FTLS and the Worker. No timings.

## Main actor declaration diagnostics

Both parsers preserve the attribute and declaration keyword offsets
for top-level `@MainActor` functions, structs, enums and extensions.
FTLS refuses their compilation until it can enforce isolation. An
attribute-only edit invalidates the scalar cache. The separate Wasm
modifier compiler performs the same check.

With Swift 6.4.2 in Swift 6 mode, Linux ARM64 and WASI type checking
accepted a main actor function calling a main actor extension and
rejected a synchronous nonisolated call to an isolated static method.
Both rejected duplicate global actor attributes.

On the same inputs as the array comparison, both Fast targets now
report unsupported `@Observable` at AgentServerConnection.swift 14:1
and unsupported `@main` at Game2048.swift 6:1. The native parser stops
at the second attribute in the Visor file before building its class.
These are diagnostic changes only.

SwiftPM passed 218 compiler and 46 reference tests. Both uncached
Bazel tests passed. The debug Chromium Worker matched 513 Swift
samples and passed the edit and recovery checks. No timings.

## Entry type checks before emission

Both parsers record a top-level `@main` struct or enum. FTLS checks
uniqueness across files and searches for a parameterless static
`main()` returning Void, including in a separate extension. A free
function cannot supply the type's method. Missing and ambiguous
candidates get diagnostics. A candidate still produces an unsupported
entry point diagnostic before object, link input or executable emission.
This is a signature check. It does not resolve inherited methods,
validate access across files or implement async startup.

Swift 6.4.2 on Linux ARM64 and WASI accepted a method supplied by
a second file. With two different entry types in separate files,
per-file type checking missed the duplicate. Whole-module checking
and module emission rejected it on both targets.

The same unchanged Fast CLI probes on both targets stop at the
`App` conformance in Game2048.swift 7:21 and at `@Observable`
in AgentServerConnection.swift 14:1. Neither app gains compiled bodies.

SwiftPM passed 219 compiler and 47 reference tests. Both uncached
Bazel tests passed. The debug Chromium Worker matched 513 Swift
samples and passed the edit and recovery checks. No timings.

## Observation declaration diagnostics

The native and SwiftSyntax parsers retain the written names and UTF-8
positions of `@Observable`, `@ObservationIgnored` and
`@ObservationTracked` in a restricted final class. These records have
no executable class layout. The parsers reject unsupported storage,
conflicts, observer bodies and backing name collisions. An ignored
property still goes through the same scalar and default checks.

An import, a local type name or a spelled qualifier cannot establish
macro identity. Even an otherwise supported declaration stops before
emission because FTLS cannot resolve the macro by module. No expansion,
tracking, ownership or runtime behavior is implemented.

On Linux ARM64 and WASI, Swift 6.4.2 accepted the scalar example and
an ignored array, and rejected an ignored Float with a Boolean default.
FTLS deliberately refuses collections here. Qualifying all three
attributes triggered a recursive expansion diagnostic and a stock
compiler trap on both targets. This case tests FTLS refusal only.

On the pinned Fast inputs, AgentServerConnection.swift now stops at
15:41 on the inheritance clause. Game2048.swift remains at 7:21 on
the App conformance. There are no additional compiled app bodies.

SwiftPM passed 220 compiler and 50 reference tests. Both uncached
Bazel tests passed. The debug Chromium Worker matched 513 Swift
samples and passed the edit and recovery checks. No timings.

## Rounded boards and card shadows

FTLS emits an ordered rounded clip and default shadow on a completed
view. Both use the existing FTV3.6 assignments. Shaker handles layout.
On the previous compiler the card stopped at `cornerRadius` at 14:14.
The shared Game2048 source still stops at 242:30 on `resetGame()`.
These probes use supplied state. They do not run the game.

The clipped 16-cell board matched 7,500 stock Swift geometry cases.
Across two keyed groups, 32 tiles retained 96 view IDs through reorder
and flag changes. A duplicate ID failed and a subsequent valid redraw
succeeded. The card kept its identity across both clip and shadow
orders and zero radii. Removing these effects produced the same board
and card Wasm as before.

SwiftPM passed 221 compiler and 50 reference tests. Both uncached Bazel
tests passed. Debug and optimized Chromium checks passed. The native
compiler and optimized Worker emitted identical Wasm for 32 fixtures.

## Tile entry scale and opacity

The previous compiler stopped at 81:14 on `scaleEffect` in the tile
probe. The guest now compares an optional enum field with nil and
selects a checked scale and opacity before the offset. The host centers
the transform and applies opacity to the whole tile. The unchanged
Game2048 source still stops at 242:30 on `resetGame()`.

The guest matched stock Swift exactly on all six values for 7,500 cases.
The 32-row reorder kept 96 IDs. Duplicate keys and an invalid enum tag
trapped without changing memory. Valid draws recovered. Debug and
optimized Chromium checks passed. Native and Worker bytes matched on
33 fixtures including the previous 32 unchanged. SwiftPM passed 222
compiler and 50 reference tests. Both uncached Bazel tests passed.

## Safe area background and multiline alignment

The earlier compiler refused the solid background modifier at 14:34
and the message's multiline alignment during snapshot emission. The
guest now marks a solid root background for safe area coverage and
keeps both layout proposals intact. It emits leading, center and
trailing alignment on Text using FTV3.6 tags.

The 20,075-byte board fixture combines the score row, tiles, both end
cards and caption. Across 120 draws it preserved IDs, card precedence,
tile effects and viewport frames. Two 32-row draws each used 15,750
bytes and kept 128 distinct view IDs after reversal and partition
changes. Duplicate keys trapped before writes and a valid draw recovered.
Swift 6.4.2 compiled all eight rendering fixtures to WASI objects
against the Isomer SDK.

This fixture omits navigation, lifecycle, gestures, card buttons and
rules. The complete Game2048 source still stops at 242:30 on
`resetGame()`. Dynamic collection edits and calls between helpers
are next for game logic.

SwiftPM passed 223 compiler and 50 reference tests. Both uncached
Bazel tests passed. Debug and optimized Chromium passed. The Worker
and native compiler emitted identical bytes for 36 guests. Across
the ten pinned samples, Counter still runs and updates twice. The
other nine keep the same diagnostics as the rounded clip build.

## First matching row and membership tests

Standalone bounded arrays now support `first(where:)` and
`contains(where:)`. The previous compiler refused the first row
projection at 14:29 on ARM64 and Wasm. The coordinate lookup from
Game2048 and its win threshold now compile in isolation. A lookup
returns an independent optional value. Both searches stop immediately
when a predicate succeeds.

Swift 6.4.2 on Linux ARM64 and WASI agreed on 4,554 outputs, including
empty and full arrays, duplicate coordinates, skipped merging tiles,
missing matches and predicate visit counts. FTLS matched both targets
with optimization on and off. SwiftPM passed 224 compiler and 50
reference tests. Both uncached Bazel tests and both Chromium builds
passed. All 36 snapshot guests retained their previous bytes.

This step leaves the screen interface and application coverage
unchanged. The next step is reading a row from supplied screen state.

## Search the current record bank

The earlier compiler refused the Int helper result at 27:52.
A Text interpolation now calls a row lookup with the same body as
Game2048's `value(at:_:)`. A condition can check for a matching row.
Both searches stop at the first match. They use the existing integer
and condition records. Searches do not change the host interface.

The 1,792-byte screen matched 396 stock Swift results across counts
0 through 32, both storage orders and six row queries. It retained
ForEach identities and recovered from duplicate keys. A tight fuel
budget distinguished an early match from a later one. Swift 6.4.2
also compiled all three lookup probes against the Isomer WASI SDK.
The combined 3.6 screen passed 198 draws. A skipped search needed no
fuel. The next valid draw recovered after fuel exhaustion.

The unchanged game still stops at 242:30 on `resetGame()`. Dynamic
row updates and action methods remain unsupported. SwiftPM passed
225 compiler and 50 reference tests. Both uncached Bazel tests and
both Chromium builds passed. Native and Worker bytes matched across
39 guests including the previous 36 unchanged.

## String defaults in a mixed module

The development container reported filesystem damage after the original
measurements. The [clean rerun](#clean-application-verification) checked
the 140-file link and ordinary application behavior. The earlier
137-file build, debugger traces and separate protocol caller remain
provisional. Repository CI covers the mixed toolchain fixture.

ARM64 Linux now emits weak hidden functions for omitted nonoptional
String arguments of supported record initializers. The parameter's
position determines its symbol. Its field determines the literal.
The mixed toolchain test failed to link three such functions before
the change. It now passes with empty, short and long strings, reordered
fields and an explicit override. An incremental edit removes just the
affected generator. Other argument types still need separate support.

On Visor `0e0ab3e1`, the first complete protocol compile stopped at a
tuple switch. A private Bazel overlay kept five files on stock Swift,
then exposed the three missing functions at link time. Keeping the
type and two dependents on stock established a working baseline of
137 of 343 unchanged implementations. With the new generators the
same revision linked 140, including 125 of 130 protocol files. Stock
still compiles 203 implementations and emits all nine modules. The
earlier 141 of 339 result describes a different revision.

Both mixed builds and stock reported 95 tests with no failures
and matched on 18 ordinary screen responses. Of 388 explicit FTLS
bodies before and 406 after, the same 123 in 53 files ran during
fixture startup and inspection.
Six instrumented screens showed different transient states from the
ordinary runs. A separate caller linked to the same protocol objects
exercised all three generators and 12 bodies in the recovered files.
Its output matched stock. SwiftPM passed 226 compiler and 50 reference
tests. Both uncached Bazel tests and 401 Wasm checks passed.

## Clean application verification

On Linux ARM64 with Swift 6.4.2, Bazel 9.4.0 and Node 22.24.0, a clean
build at FTLS `a581a785` reproduced the VisorHeadless link on Visor
`0e0ab3e1`. Both builds used the same Swift sources. The audit matched
each object to a compile action, a link input and a linker argument.
The FTLS file list, source ownership, direct object list and default
generator names matched the earlier digests.

| Visor module | FTLS implementations | Stock implementations |
| --- | ---: | ---: |
| VisorProtocol | 125 | 5 |
| VisorServices | 6 | 14 |
| MessageCache | 3 | 7 |
| VisorClient | 5 | 64 |
| VisorUI | 1 | 102 |
| VisorHeadless, VisorCamera, VisorPasteboard, VisorSpeechModels | 0 | 11 |
| Total | 140 | 203 |

The mixed executable linked five FTLS objects containing 406 explicit
functions. All 2,870 strong text symbols and 15 weak default argument
generators were present. Stock emitted all nine modules. Neither
executable had a writable executable load segment.

Stock and mixed each passed the uncached test run. Three comparisons of
whole screen responses used the same executables and sorted JSON keys.

1. The first stopped at chat. Only mixed showed “Waiting for approval”.
   Eight more launches of each build in alternating order all matched
   the first mixed response. Stock alone produced both states.
2. The second matched 17 of 18 screens. On turn, stock showed a disabled
   Send button. Mixed showed Stop and “Thinking…”.
3. The third matched all 18. For chat and turn, each process supplied
   three observations. The check selected the first showing “Waiting
   for approval” and “Thinking…” respectively. Both builds reached
   each requested state on the first read. The other 16 screens also
   matched on their first read.

Three other checks reproduced their earlier results on this machine.

- FTLS `a581a785` stopped on the unchanged Game2048 project from Shaker
  `4d71793f` at 242:30, expecting `->` at the body of `resetGame()`.
- At `b9e6fd97`, 4,095 row edits matched stock Swift with full memory
  checks and successful redraws. All 19 traps preserved memory and
  the same reduced-fuel instance recovered.
- At `f954a88c`, all 4,554 search results matched byte for byte across
  stock Swift on ARM64 and WASI and FTLS on ARM64 and Wasm with
  optimization enabled and disabled.

### Bounded tuple arrays

Standalone functions can store scalar tuples in a bounded array.
The new stock comparison exercises 544 selections across empty,
partial and full grids and 32 copy and update cases with labeled
components. The two Wasm refusal cases cover a read from an empty
array and an append beyond capacity.

This covers the shape of the free-cell list used by Game2048. The
standalone probe does not run the view's spawn method or reset action.

### Snapshot action methods

A root button can call a parameterless screen method. Calls expand
before state-write checks, with source locations retained for errors.
The regression cases compare the resulting Wasm with inline actions,
including two buttons calling the same method.

This is a prerequisite for resetGame. The full method needs further
work, including calls with arguments and repeated writes to state.

### Record edits and nested searches

A snapshot action can append a checked record or replace one at a
validated index. Both operations stage the complete vector. Regression
cases cover capacity, duplicate IDs, invalid indices, late traps and
recovery. The row-search fixture now also nests two searches inside a
conditional arm and runs a third after the conditional. It checks
that a skipped arm consumes no search fuel and the following lookup
starts from the beginning.

### Reading an earlier write in a row action

The row scan preserves the result of an earlier set insertion until
commit. The combined fixture compares every byte on a late duplicate
row trap, insertion into a sorted set and insertion of an existing key.

An append or indexed replacement can read the result of an earlier
scalar assignment in the same action. The guest retains that value
in a local until the complete row passes validation. Regression cases
cover computed IDs and indices, malformed input cells and recovery
after a duplicate key.

### Sequential snapshot writes

Int and Bool state can be written more than once in a button
action, including through repeated calls to a helper. The compiler
keeps intermediate values in private locals, checks every operation
and publishes the last value of each slot. A row edit captures the
values at its position in the sequence.

Regression cases cover the 128-assignment limit, an overflow before
an overwrite, fuel exhaustion, repeated toggles and scalar writes
on both sides of an append.

### Sequential record edits

The CI fixture starts with 32 rows. A late overflow must preserve the
entire page. On the same instance, compare 32 successive clear and
repopulate actions against stock Swift, committing each successful
candidate for the next call. The ID counter survives each clear.

A snapshot action can clear a vector and append twice through calls to
the same method. Each edit sees the current count, keys and scalar
values. The guest checks every step before publishing any candidate
cells. This uses the existing 3.6 representation.

Regression cases cover key reuse, a duplicate before a clear, an invalid
second index, exhaustion of capacity or fuel and a reset on a full bank.
The [PR 157 check](https://github.com/AttilaTheFun/ftls/actions/runs/52665902303/job/162985307493)
ran the same tree as `a848851a`. SwiftPM passed 231 compiler tests,
10 inventory tests and 41 differential tests. The snapshot action and
trap checks passed with both the SwiftPM and Bazel builds.

The clean browser Worker at that revision passed 11 input cases,
including eight traps. After a late failure the same guest committed
32 successive resets with 64 distinct row IDs. The unchanged Game2048
source now stops at 262:50 on the labeled tuple returned by `plan(_:)`.
The reset fixture exercises the storage operations. The game's own
spawn method still needs arguments, searches and local control flow.

## VisorHeadless at fb1113e8

The Linux ARM64 baseline at FTLS `a848851a` links **113 of 345**
unchanged Visor implementations. The earlier 140 of 343 run used a
different Visor revision. Both runs used Swift 6.4.2. A disposable
Bazel overlay assigns primary files without editing the Swift sources.
The overlay here uses a separate protocol file list from the older
`--whole-protocol` example in Applications.md.

| Module | Linked through FTLS | Total | First obstacle in a whole-module replay |
| --- | ---: | ---: | --- |
| VisorProtocol | 98 | 132 | Tuple switch in `AgentProxyEntryInfo.opens` |
| VisorServices | 6 | 20 | `@MainActor` on `VisorDictationService` |
| MessageCache | 3 | 10 | The `MemoryStorage` class |
| VisorClient | 5 | 69 | `AccountAuthenticator` conformance to `AgentServerAuthenticator` |
| VisorUI | 1 | 103 | `AccountSection` conformance to `View` |
| Headless, Camera, Pasteboard, SpeechModels | 0 | 11 | Stock only, no standalone replay |

The first split compiled 121 protocol files through FTLS but failed
to link. The stock `ContainerStatus+JSON.swift` object needs the
internal `json` getter and `init(json:)` on both `AgentRouteCatalog`
and `ContainerAntigravity`. Moving those definitions and their
dependencies to stock required 23 additional stock primary files.
The failed split earns no linked coverage.

The successful split links five FTLS objects. The audit traced sources
through Bazel actions, inputs and linker arguments. It found all 280
explicit function bodies, 2,121 strong text symbols and 15 weak default
argument generators. Stock Swift emits all nine modules. Neither
executable has a writable executable segment.

Both executables passed the uncached test run. All 18 first screen reads
matched. A separate comparison checked the full JSON at approval in
chat and six ordered states in turn, including both visits to the
responding state. All seven matched. Six ConnectForm responses and
152 results from a separately linked Swift caller also matched.
These checks exercise part of the linked code. The caller and
standalone compiler replays contribute no files to the total.

### Internal String getters across Swift primary files

Linux ARM64 uses the Swift name and return convention for an internal
String extension getter returning String. Split objects use hidden
visibility on its definition and on references from the same module.
Private and fileprivate members retain local names. The public Swift
interface excludes the internal member.

The mixed Bazel test calls a trimming getter from a stock primary.
The native fixture checks ELF symbols and clients of whole and split
objects. The VisorUI overlay now also selects `String+Trimmed.swift`.
It has the same blob at Visor `9087f9d6`, `0e0ab3e1` and `fb1113e8`.

At `fb1113e8` that file alone changed compiler. The linked count rose
from 113 to **114 of 345**, including two of 103 VisorUI files. The
five FTLS objects now supply 281 explicit functions and 2,122 strong
text symbols. Stock still emits all nine modules.

Twelve stock VisorUI objects reference the hidden getter. LLDB traced
the getter during the same six ConnectForm frames before and after the
change. Each trace recorded 60 calls in the same order, including 22
from ConnectForm. The traced responses matched the untraced ones.
Stock and mixed each passed the uncached test run. Their 18 first
reads, seven named states and 152 separate caller results matched.
Adding `AgentProxyEntryInfo.swift` in a standalone replay still stops at
45:19 on the tuple switch.

SwiftPM passed 233 compiler, 10 inventory and 41 differential tests.
Both Bazel test targets passed uncached. The mixed toolchain test also
passed with the FTLS worker enabled. The native String checks passed
with both drivers. Integer and snapshot checks exercised ARM64 and
Node's Wasm engine, including traps and recovery.

### Boolean tuple switches in local bindings

A switch can initialize a local binding. Patterns on tuples of two to
eight Booleans check arity and component types. Only unguarded literal
combinations count toward exhaustiveness. Fast and Compatible infer the
result from the first arm. Explicit requires a result type.

On Visor `fb1113e8`, a standalone replay adding
`AgentProxyEntryInfo.swift` to the 98 protocol files now parses the
switch at 45:19. Native module emission stops at 43:16, the declaration
of the optional String getter `opens`. The diagnostic misleadingly asks
for a record initializer. The body also needs String array membership
and slice joining.

The linked split at this revision stayed at **114 of 345** with the
same files and all nine modules emitted by stock. Stock and mixed each
passed the uncached test run. All 18 first screen reads, seven ordered
states, six ConnectForm frames and 152 separate caller results matched.
The linked app still uses the stock implementation of `opens`.

SwiftPM passed 234 compiler, 10 inventory and 42 differential tests.
The SwiftSyntax and native parsers agreed on a local switch binding.
All eight combinations of two Boolean inputs and a guard matched
stock Swift on ARM64 and Wasm at both optimization levels. Both
uncached Bazel targets and the separate FTLS worker test passed.

In a separate ARM64 check, a stock caller retained batches of Strings
from two inferred switch bindings and printed them in reverse order.
All 256 results matched stock byte for byte in Fast and Compatible,
with optimization enabled and disabled.

### Internal payload enum entry points

A stock primary can now call a supported internal getter returning a
payload enum or a failable initializer taking one. Linux ARM64 emits
the Swift entry point and its FTLS body with hidden visibility. Neither
enters the public interface. Private members and internal layouts
without a supported Swift entry point keep their local calling
convention. A stock reference to a missing entry point fails to link.

In the VisorHeadless build at `fb1113e8`, stock
`ContainerStatus+JSON.swift` references both members on
`AgentRouteCatalog` and `ContainerAntigravity`. The link audit checked
all four undefined references, the hidden definitions in the FTLS
object and the final executable's definitions.

With those calls resolved, FTLS supplies **137 of 345** linked
implementations, up from 114 on the same revision. VisorProtocol rose
from 98 to 121 of 132. All 23 changes went from stock to FTLS. The
other eight modules kept their previous split. The five FTLS objects
account for 389 explicit functions, 2,699 strong text symbols and 15
default argument generators. Stock Swift still emits all nine modules.

Stock and mixed builds each passed the uncached test run. All seven
ordered chat and turn states, six ConnectForm frames and 152 results
from the previous independent caller matched. A separate stock Swift
caller exercised the two types through `ContainerStatus`, including
malformed inputs. All 76 results matched. LLDB hit all four entry
points in that caller. The link audit alone cannot establish which
of those paths ran in the headless app.

The first screen reads matched on 17 of 18 screens. The mixed
Inspector initially lacked “Waiting for approval” above ✋. In six
additional pairs with the input pipe open, a stock first read had the
identical omission. All twelve reads at the approval state matched.
In 24 further pairs, each process received a single request on
startup. All 48 showed the label. Future comparisons keep the first
read and also check Inspector at the named approval state.

SwiftPM passed 235 compiler, 10 inventory and 42 differential tests.
Both Bazel targets passed uncached, as did a separate run of the
mixed target with the FTLS worker enabled. Both drivers passed the
whole and split ELF checks. The integer and snapshot suites also
exercised Wasm execution, traps and recovery.

### Optional String getters on mixed records

The getter `AgentProxyEntryInfo.opens` tests membership in String
arrays, joins a slice after dropping trailing elements and chooses
between a String and an optional array endpoint. Mixed records with
a leading String and supported String, list, Int and Bool fields can
expose optional String getters in interface format 81.

The joined slice checks an explicit drop count before evaluating the
separator. The ARM64 probe supplies a negative count and a separator
that would itself read past the end of its array.

The ABI fixture covers hidden and visible results, four membership
combinations, empty through multi-element paths and drop counts beyond
the end. It uses a stock Swift caller and includes heap-backed strings.

On Visor `fb1113e8`, `AgentProxyEntryInfo.swift` moved from stock to
FTLS. The linked count rose from 137 to **138 of 345** files, including
122 of 132 in VisorProtocol. All other files kept the same compiler.
Stock Swift still emits all nine modules. The audit counted 393 explicit
functions, 2,752 strong text symbols and 15 default argument generators
across the five FTLS objects.

Both VisorHeadless builds passed the uncached test run. First reads matched
on 17 of 18 screens. Inspector again lacked “Waiting for approval” on
the first mixed read. The 15 static screens, eight named states and
six ConnectForm frames matched. All 152 independent caller results and
76 JSON cases matched. LLDB traced all 64 calls to `opens` in the
separate Swift caller, including 32 nil results. The headless link
establishes symbol ownership, with no claim about UI calls to `opens`.

When a payload enum getter or failable initializer stays internal
because its record layout lacks a Swift entry point, the driver
reports the member, location and unavailable symbol. The note is
omitted for type checking and machine-readable metrics. Replaying
the five FTLS actions with the new driver named `Envelope.json` at
`Envelope+JSON.swift:109:9` and reproduced all five linked object
files byte for byte.

SwiftPM passed 236 compiler, 10 inventory and 42 differential tests.
Both uncached Bazel targets and the separate FTLS worker test passed.
Both drivers passed the ARM64 String tests and the integer and
snapshot checks including independent Wasm execution.

### Optional record fields alongside packed enums on Linux ARM64

At Visor `fb1113e8`, `ServerControlsChange` holds separate optional
image settings for the Sessions and Admin containers. Its factory
and JSON conversion must preserve both values independently.

Validate each optional child of a packed payload record. Each must use
a compact indirect layout with its own spare representation and be absent
from the initializer parameters. The existing descriptor table carries
one entry per field. Interface version 82 distinguishes this combination
from version 76 with just one embedded record.

The interface tests cover a stale size, a duplicate field index, a
mismatched version, a required child and an explicit child parameter.
The Linux client compares stock and FTLS offsets, size and stride. Two
three-string fields flank a four-string field and a packed enum. The
client copies the record through an array, changes only the fourth string
and checks both concrete and generic equality before and after clearing
each child.

FTLS now supplies **140 of 345** linked VisorHeadless implementations,
up from 138 on the same revision. Only `ServerControlsChange.swift`
and `ServerControlsChange+JSON.swift` moved to FTLS. VisorProtocol
reached 124 of 132. The five FTLS objects supply 404 explicit functions,
2,863 strong text symbols and 15 default argument generators. Stock
Swift still emits all nine Visor modules.

Stock and mixed each passed the uncached test run. The first reads matched
on 17 of 18 screens. The initial mixed Inspector matched the earlier
stock read without “Waiting for approval”. The 15 static screens,
eight named states and six ConnectForm frames matched. The separate
callers matched stock on 152 outputs and 76 JSON cases. LLDB traced
96 calls to the image factory, 64 JSON getter calls and 65 JSON
initializations in the independent caller.

SwiftPM passed 236 compiler tests, 10 inventory tests and 42
differential tests. Both SwiftPM and Bazel drivers passed the ARM64
and independent Wasm checks, including snapshot actions and traps.
Both uncached Bazel test targets and the separate toolchain test
with the FTLS worker enabled passed.

#### Remaining module blockers at Visor fb1113e8

Standalone replays of the five mixed modules accepted their current
FTLS inputs. Adding the remaining files exposed these first blockers.

| Module | FTLS files linked | First blocker in the full module |
| --- | ---: | --- |
| VisorProtocol | 124/132 | `AgentProgramChoice` needs Codable on its record layout. |
| VisorServices | 6/20 | `VisorDictationService` declares a main-actor protocol. |
| MessageCache | 3/10 | `MemoryStorage` is a final class conforming to `MessageStorage`. |
| VisorClient | 5/69 | `AccountAuthenticator` needs the `AgentServerAuthenticator` conformance. |
| VisorUI | 2/103 | `AccountSection` declares a main-actor SwiftUI View. |

Smaller probes also stopped at the imported `TranscriptEntry.Role`
field in MessageCache, the optional labeled tuple result of
`VisorNotificationID.target(of:)` and the optional dictionary of
arrays in `ContainerStatus.routes`. These are compilation probes.
The other four modules account for 11 stock implementations.

### VisorHeadless at a382febf

The same compiler produced both baselines. The newer Visor revision
adds three box files and changes the settings record and JSON conversion.

| Visor | FTLS in VisorProtocol | FTLS across VisorHeadless | Stock module emissions |
| --- | ---: | ---: | ---: |
| `fb1113e8` | 124/132 | 140/345 | 9 |
| `a382febf` | 122/135 | 138/348 | 9 |

The two settings files returned to stock. The three new box files
also use stock. An isolated compile of `ContainerBox` stopped at its
initializer and `ContainerBoxes` stopped at static initialization.
The application link included 393 explicit functions and 2,755 strong
text symbols from five FTLS objects, plus 15 default argument generators.
Stock and mixed each passed the uncached test run. All 18 first reads,
15 static screens, eight named states and six ConnectForm frames
matched. Separate callers agreed on all 152 outputs, 76 JSON cases and
43 box and session cases.

#### Optional String arrays in packed records

Adding `[String]?` alongside the payload enum in `ServerControlsChange`
made the record ineligible for native layout. The generic layout check
then reported more than 128 lanes. Keep the existing limits of 128 for
generic layouts and 500 for supported native records. Check the native
boundary at 499, 500 and 501 lanes.

Allow a single optional array of strings omitted from the packed
initializer. It uses zero for nil and leaves the leading optional
String as the spare field. Reject required arrays, dictionaries, arrays
of records, additional arrays and explicit array arguments to this
initializer. Interface version 83 identifies the new combination.

The compiler also rejects imported layouts that put a payload tag
and an array in the same field. The client checks nil and empty arrays
separately, copies and mutates strings while keeping a payload and
a nested record alive, and checks concrete and generic equality.

On Visor `a382febf`, the linked count rose from **138 to 140 of 348**.
Only `ServerControlsChange.swift` and `ServerControlsChange+JSON.swift`
moved back to FTLS, taking VisorProtocol to 124 of 135. The two
corresponding stock objects disappeared from the link, leaving 213
direct inputs. The five FTLS objects now contribute 405 explicit
functions, 2,874 strong text symbols and 15 default argument generators.
Stock Swift still emits all nine Visor modules.

Stock and mixed each passed the uncached test run. The independent clients
matched stock on 152 outputs, 76 JSON cases and 43 box and session cases.
Under LLDB the independent mixed client invoked the FTLS box settings
factory 18 times, JSON getter 36 times and initializer 19 times. The
headless application linked all three symbols. Its tests do not
establish those call counts.

The first reads matched for 17 of 18 screens. On the sign-in fixture
stock showed the alert and mixed showed the chat beneath it. In 48
additional single starts per build, stock showed that exact chat twice
and mixed three times. Every other read matched the original alert.
Visor's own test waits for the sign-in title or the Open Sign-In Page
button. In 12 further pairs all 24 first reads met that condition and
the full alerts matched. Both builds agreed on 14 static screens, nine
named phases across chat, turn, Inspector and sign-in, and six
ConnectForm frames.

On Linux ARM64 with Swift 6.4.2, SwiftPM passed 236 compiler tests,
10 inventory tests and 42 differential tests. Both drivers passed
the ARM64 and Wasm checks, including snapshot state and traps. Both
uncached Bazel targets and the separate worker test passed.

## Linux ARM64 protocol descriptors

FTLS now emits descriptors, requirement tables, registration entries
and reflection records for a subset of public protocols. Interface
version 84 preserves main-actor isolation, class and Sendable constraints,
get-only properties and method signatures including async and throws.
Both parsers reject method bodies here. Associated types, callbacks,
default implementations and FTLS-generated calls through these
protocols remain open.

A separate interface check rejects an embedded record occupying a
payload enum field. The tests put both the first and a later child
in an array slot and in an enum slot, keeping all original fields
covered. The existing child check already rejected the array cases.

### Standalone VisorServices check

Eight unchanged sources from Visor `a382febf` include six value files
and two protocol declarations. The descriptor and requirements-base
symbols for `VisorWidgetService` and `VisorDictationService` matched
stock. A Swift 6 client supplied a main-actor class implementing both
protocols, cast it from Any, and exercised getters, calls, async
results and a thrown error on four inputs.

All three combinations passed at both `-Onone` and `-O`.

| Client module | Linked object |
| --- | --- |
| Stock | Stock |
| Stock | FTLS |
| Swift module built from FTLS declarations | FTLS |

The client and its conformances came from stock Swift. A separate
driver test checked that a call outside the main actor is refused.
On Linux ARM64 with Swift 6.4.2, 237 compiler, 10 inventory and 43
differential tests passed. The SwiftPM and Bazel drivers passed the
ARM64 and Wasm checks including snapshot actions and traps. Both
uncached Bazel targets and the additional worker test passed.

### Protocol metadata in VisorHeadless

At Visor `a382febf`, FTLS still supplies the same **140 implementation
files out of 348**. It now supplies two more files containing only
protocol declarations. In VisorServices this means six implementations
and two declarations among 20 files. The stock primary objects for
`VisorDictationService` and `VisorWidgetService` left the link, taking
direct object inputs from 213 to 211. The five FTLS objects still supply
405 explicit functions, 2,874 strong text symbols and 15 default
argument generators. Stock Swift emits all nine Visor modules.

In both executables, each protocol registered exactly once with the
same name, module, class constraint and requirement base offset.
All seven dictation requirement flags and the widget flag matched in
order. A separate rules_swift client exercised both protocols on four
inputs. The headless tests establish linkage and app behavior. They
do not establish delivery of device services.

Stock and mixed each passed the test run. All 18 first reads matched, as
did 14 static screens, nine named phases across the four dynamic
screens and six ConnectForm frames. The other clients still matched
on 152 outputs, 76 JSON cases and 43 box and session cases.

### Correction to the mixed Visor language mode

From [the first mixed services run](#mixed-visorservices-implementations)
through [six service files](#six-visorservices-files-in-the-linux-overlay),
[clean verification](#clean-application-verification), the
[fb1113e8 series](#visorheadless-at-fb1113e8) and the
[a382febf series](#visorheadless-at-a382febf) including
[protocol metadata](#protocol-metadata-in-visorheadless), the overlay
compiled the remaining VisorServices primaries and emitted that module
in Swift 6 language mode. The original Bazel target at `a382febf`
uses Swift 5. The toolchain version in both comparisons is Swift 6.4.2.

We checked the stock and mixed action graphs at `a382febf` and read
each FTLS interface. Before this fix, the split VisorProtocol target
also used Swift 6 for the two stock actions. The other three mixed
targets already used Swift 5 there. All five FTLS actions and their
textual headers used Swift 6.

| Module | Original | Earlier mixed primaries and module | Earlier FTLS action and header | Corrected actions and header |
| --- | ---: | ---: | ---: | ---: |
| MessageCache | 5 | 5 | 6 | 5 |
| VisorClient | 5 | 5 | 6 | 5 |
| VisorProtocol | 5 | 6 | 6 | 5 |
| VisorServices | 5 | 6 | 6 | 5 |
| VisorUI | 5 | 5 | 6 | 5 |

The mixed rule now requires a language mode. A Bazel query omitting
it failed as expected. The driver preserved both explicit modes in
separate interfaces. This covers the mode passed to the tools and the
interface seen by clients. Full Swift 5 and 6 language checking remains
open.

The corrected Linux ARM64 run at Visor `a382febf` retained **140
implementation files and two protocol declarations out of 348**.
The list of 211 direct object paths was unchanged. Stock Swift still emitted
all nine modules. The protocol records and requirement flags matched.
Both builds passed the test run. We retained all 18 first reads per build.
We did not rerun the older Visor revisions.

On the first read, **17 of 18** screens matched. Only stock showed
“Waiting for approval” on `model-refused`. The three previous mixed
runs at this Visor revision and six at `fb1113e8` matched stock on
that first read with the text visible. The corrected run preserved
both first responses. These are additional single launches of the
same binaries, counting responses **without** the line.

| Launch conditions | Stock | Mixed |
| --- | ---: | ---: |
| Alternating, stock first | 0/48 | 2/48 |
| One CPU | 4/16 | 3/16 |
| One CPU shared with a busy process | 2/16 | 7/16 |
| Alternating, mixed first | 0/48 | 4/48 |

Both programs returned exactly the same two states. The fixture sends
a turn with a pending approval in a task after subscription. Isomer's
`ls` waits for stable frames or a deadline. It can return before the
approval line renders. In a separate one-CPU series, one of 16 stock
processes and seven of 16 mixed processes omitted it on the first
read. All eight showed it on their second read in the same process,
without a user action.
The harness now checks this fixture at the named approval phase and
keeps the first read separately. All 13 static screens, ten named
phases and six ConnectForm frames matched. The four clients also
matched on 152, 76, 43 and four results. These observations establish
that both states are reachable in both builds. Their frequencies may
differ.

SwiftPM passed 237 compiler tests. The reference suites passed 10
inventory and 43 differential tests. Both drivers passed the ARM64
and independent Wasm checks, including snapshot traps. Both uncached
Bazel targets and the separate compiler worker test passed.

### VisorServices callback requirements

Linux ARM64 protocol declarations can now include synchronous
`@escaping @Sendable` callbacks returning Void, optionally isolated
to the main actor. Optional callback properties require `@MainActor`
or `@Sendable`. A writable property adds setter and modify entries
after the getter. Both parsers preserve the attributes. Interface
version 85 carries these requirements. Existing protocols without
callbacks stay on 84.

On ten unchanged sources at Visor `a382febf`, a stock Swift class
conformed to four protocols. Through protocol values the client
stored a sample callback and a main-actor level callback, invoked
them later, installed and swapped out a change handler and called the
saved handler again. The same four inputs passed in Swift 5 and 6 at
`-Onone` and `-O` with each of the three module and object combinations
used in the [earlier check](#standalone-visorservices-check).

A separate client checked all four combinations of Swift 5 and 6
module and client modes with both module producers. Matching modes
passed. With a Swift 5 module the Swift 6 client rejected the
conformance on sendability. With a Swift 6 module the Swift 5 client
rejected the inout swap because it could store a non-Sendable closure.

The mixed app now links **140 implementations and four declaration
files out of 348**, previously 140 and two. The two additional files
are `VisorMicrophone` and `VisorNetworkService`. Direct object inputs
fell from 211 to 209. Each protocol registered once in each executable
with matching requirement flags in order. All five mixed modules
still use Swift 5 throughout. Stock Swift emits all nine full modules.
The independent client supplies the conformances. Hardware access and
FTLS-generated calls through protocol values remain unverified.

Both headless builds passed the test run. All 18 first reads
matched in this run. The 13 static screens, ten named phases, six
ConnectForm frames and four clients matched. The compiler suite passed
238 tests and the reference suites passed 10 and 43. Both drivers
passed the Linux ARM64
and independent Wasm checks. The two uncached Bazel targets and the
separate worker check passed.

### Visor approval status on the first read

At Visor `a382febf` the language-mode check matched 17 of 18 first
reads. Only the mixed transcript lacked “Waiting for approval” on
the model refusal. The previous nine comparisons and the callback
run had matched on that screen. The pending Bash command, Deny and
Allow were already present. Both executables produced both screen
hashes without instrumentation. The named-phase pilot matched in
eight pairs and the final pair.

First reads missing that line on the same two language-mode binaries
are listed separately because scheduling and instrumentation varied.

| Launch conditions | Stock | Mixed |
| --- | ---: | ---: |
| Idle, alternating from stock | 0/48 | 2/48 |
| Idle, reversed | 0/48 | 4/48 |
| One CPU | 4/16 | 3/16 |
| One CPU with a busy neighbour | 2/16 | 7/16 |
| One CPU, two reads per process | 1/16 | 7/16 |
| LLDB, frame and turn stops | 0/30 | 0/30 |
| LLDB, label stop on one CPU | 0/16 | 0/16 |
| Same with a busy neighbour | 4/12 | 3/12 |
| Busy neighbour, chat, turn and label stops | 7/10 | 5/10 |

None of the measured intervals explained the idle difference of
0/96 versus 6/96. The mixed first frame came earlier in 15 of 30
pairs and its gap to the turn was longer in 17 of 30. The respective
median gaps were 58.76 ms stock and 59.34 ms mixed. LLDB affects
scheduling. In the uninstrumented two-read series, all eight delayed
labels appeared on the second read without further input.

The session applies the waiting turn before the approval. AgentScreen
computes activity when constructing chat, while the composer reads
pendingApproval later in its own closure. The row uses the supplied
label directly. In all 12 early replies in the last series the chat
was built before the turn update. The first response was already
written when chat selected the approval string. All 12 showed the
label on the next read. The other eight selected it before output.
FTLS supplies TurnState, its JSON and precedence extensions and
TurnWait in the mixed build. Stock Swift supplies the session, the
words switch and the views in both. Visor and Isomer have the finding.
Keep the raw first reads alongside the named phases.

### Protocol extension defaults in VisorServices

Both parsers accept public instance methods on unconstrained extensions
of local public protocols. The first subset matches a synchronous,
nonthrowing, parameterless requirement returning Void, Bool or Int.
Bodies can be empty for Void or use scalar expressions independent
of the receiver. References, calls, access to Self and unsupported
signatures produce diagnostics. Default methods stay out of free
function lookup. Interface version 86 carries the matching method
names. Earlier interfaces keep their existing versions.

The Linux ARM64 object exports the Swift extension entry point. In
a split build the extension file supplies code and the protocol file
supplies metadata. The protocol table retains zero default pointers
as in the stock build. A stock conformer supplies the witness that
calls the extension. The driver checks default results of 42 and true,
an override returning false, and main-actor isolation in the interface.

For Visor `a382febf` the eleventh unchanged VisorServices source is
`VisorNotificationService.swift`. Its default registration method
deliberately does nothing. A stock client calls the default and a counting
override directly, then through protocol values. Only the override
increments the counter in each pair. The client references the same
extension symbol with either module. All twelve combinations of Swift 5 or 6, `-Onone`
or `-O`, and the three [module and object combinations](#standalone-visorservices-check)
agreed. This tests dispatch by the stock caller. FTLS-generated
witness calls and actual push registration remain separate work.

At the same Visor revision the linked implementation count rises
from **140 to 141 of 348**, plus the same four declaration-only files.
The previous mixed link listed the stock notification object as a
lazy input. Its default symbol was absent from that executable.
The new link removes that input and includes the FTLS symbol.
Direct object inputs fall from 209 to 208. Each of the five service
protocols registers once in both executables, with the same
requirement flags and order. Stock Swift still emits all nine full
modules. All five mixed modules retain Swift 5 throughout.

Each headless build passed the test run. On the first read, 17 of 18
screens matched. For sign-in the stock app showed the alert on read
one. The mixed app showed chat and then the identical alert on read
two. Both showed the approval label on read one.
The 13 static screens, ten named phases, six ConnectForm frames and
four clients matched. The independent clients supplied 152, 76, 43
and four outputs respectively. The new client exercises the default
method directly and through a protocol value. The headless app links
it, with no evidence that the app itself called it.

SwiftPM passed 239 tests and the reference suites passed 10 and 43.
Both uncached Bazel targets, the separate worker test and the
Linux ARM64 and independent Wasm checks with both drivers passed.

### Borrowed protocol getters

In Linux ARM64 native modules, a public function can read a Bool
getter through a borrowed `any P` value. This first [calling
convention](Documentation/Architecture.md#borrowing-a-swift-protocol-value-on-linux-arm64)
requires a local protocol and a single direct read. It excludes
actor-isolated and class-bound protocols, method calls and escaping
the input. A class may conform to an unconstrained protocol. The
textual interface imports `_Concurrency` for async requirements even
when there are no callback or global actor annotations. The previous
emitter could omit that import from standalone modules as far back
as #164. None of the service interfaces used in #164–167 hit this case.
Every protocol in those partitions was annotated `@MainActor`.

A stock Swift client called two FTLS readers, which dispatched into
stock conformances from another module. The tests cover a three-word
value, a four-word value and a class. They check both getter slots,
mutation between calls, unchanged reference count across the calls
and deallocation at scope exit. The stock control showed why both
reference counts must be measured outside the assertion. Its
autoclosure can capture the object.

At Visor `a382febf`, an independent client combined the unchanged
`VisorTextCleanup.swift` with a separate FTLS function reading
`isAvailable`. A stock provider supplied both answers. Another 960
results exercised `VisorCleanupCheck.accepts` around both length limits,
including whitespace, newlines and multibyte graphemes. All 962 outputs
matched in each of three module/object combinations at `-Onone` and
`-O`. This is a standalone check. Linked coverage stays at **141
implementations and four declaration-only files out of 348**.

The getter occurs in `WhisperDictationService.swift` outside the
headless application. The full caller also needs optional binding,
stored services and async calls. In `AgentServerConnection.swift`,
`network.hasVPN` uses the class-bound main-actor `VisorNetworkService`.
The isolated call still produces a diagnostic. Exercising that
requirement also needs a class-bound witness layout.

SwiftPM passed 240 tests. The reference suites passed 10 and 44.
The two uncached Bazel targets and separate worker test passed.
Both drivers passed the cross-module calls at `-Onone` and `-O`,
the other Linux ARM64 checks and independent Wasm execution.

### Linked Visor text cleanup

At Visor `a382febf` the mixed headless build moves from **141 to
142 implementation files out of 348**, with four declaration-only
files in both runs. Only `VisorTextCleanup.swift` changed compiler.
The mixed build has 207 direct object inputs, down from 208. All six
service protocols register once in each binary. Requirement flags
and order match. All five mixed modules retain Swift 5 throughout.
Stock Swift emits all nine full modules.

The linked app contains the FTLS `VisorCleanupCheck.accepts(_:for:)`.
A separate Bazel client calls it on 960 inputs per build. They cover
empty and trimmed strings, Unicode graphemes and both length limits.
The client checks results against the expected threshold. These
checks do not exercise speech recognition or the async cleanup method.

Both headless builds passed the test run. Seventeen of 18 first reads
matched. Sign-in showed chat on the first mixed read and the identical
alert on read two. All 13 static screens, ten named phases, six
ConnectForm frames and the four clients matched.

The borrowed getter check now includes a 16-byte SIMD value with
16-byte alignment. It fits the three-word buffer by size. Its first
word is zero, while the container starts with a nonzero box reference.
The test wraps the protocol value to inspect the container. Passing
it directly to `withUnsafeBytes` implicitly opens the existential
and exposes only the payload.

SwiftPM passed 240 tests and the reference suites passed 10 and 44.
Both drivers passed the alignment check, the other Linux ARM64
checks and independent Wasm execution. The two uncached Bazel test
targets and the separate compiler worker test passed.

### Main-actor getters

A public `@MainActor` function can read a synchronous Bool requirement
through a borrowed `any P` on Linux ARM64. Interface 88 carries the
function's isolation even when the protocol itself is unisolated.
Both parsers reject a plain reader on an isolated protocol. An edit
that removes the annotation causes a fresh check across source files.

In Swift 5 and 6 modes, stock Swift rejected the unisolated read and
the off-actor call through both the stock and FTLS interfaces. An
on-actor client supplied a class conforming to an unconstrained protocol.
Its getter checked the executor and counted one call per read for 32
alternating values. The compiler emits no hop or asynchronous call.

With the unchanged `VisorNetworkService.swift` from Visor `a382febf`,
a separate isolated reader of `hasVPN` now reaches the class constraint
diagnostic. Stock Swift passes that protocol value in two registers.
Supporting that layout is a separate step. Linked coverage stays at
142 implementations plus four declaration-only files out of 348.

Swift 6.4.2 on Linux ARM64 passed 241 SwiftPM tests and the two
reference suites of 10 and 44 tests. Both drivers passed the isolated
calls and refusals, other native checks and independent Wasm execution.
Both uncached Bazel targets and the separate worker test passed.

### Class-bound getters

On Linux ARM64, interface 89 records the two-word layout for a
borrowed `any P` where `P: AnyObject`. An edit adding or removing
the class constraint changes the reader object even though the
getter expression and Swift symbol are unchanged.

At Visor `a382febf` a separate `@MainActor` reader compiled alongside
the original `VisorNetworkService.swift` calls `hasVPN`. A stock Swift
module supplied the conforming class and a subclass that overrides the
getter. Each run checked 128 results per class, one invocation per
read, main-actor isolation, balanced reference counts and deallocation.
The 256 output lines matched across 12 runs covering Swift 5 and 6,
`-Onone` and `-O`, and three combinations of headers and objects.
Those combinations were stock throughout, stock headers with FTLS
objects, and FTLS headers and objects.

This exercise stops at the protocol boundary. The full
`AgentServerConnection` caller is still stock Swift. Linked Visor
coverage remains 142 implementations and four declaration-only
files out of 348.

The SwiftPM and Bazel drivers both exercised the two layouts with
a class and overriding subclass from a separate module. Both passed
the native and independent Wasm checks. SwiftPM passed 242 tests.
The reference suites passed 10 and 44. Both uncached Bazel targets
and the separate worker test passed.

### String scanning across conditional compilation

The conditional compilation pass now matches interpolation parentheses
and resumes the original delimiter, including inside disabled branches.
This keeps literal `#if`, `//` and `/*` after an interpolation out of the
directive and comment scanners. Both parsers preserve the original
UTF-8 coordinates of expressions. They normalize raw and multiline
literal segments after the closing delimiter fixes the indentation.
A completely empty line may omit indentation. A whitespace-only line
must have the full prefix.

At Visor `a382febf`, all ten string failures now pass conditional
scanning. The new first refusals are grouped below.

| Next requirement | Files |
|---|---|
| View conformance | AgentScreen, ComposeSessionSheet, SessionExportSheet, SignInCodeSheet, SuperCompactSheet, VisorRootView |
| Main-actor members | VisorFixture, View+AttachmentPickers |
| Class declarations | SQLiteStorage, ProgressDownload |

These were compiler probes against the existing FTLS partitions.
Linked coverage remains 142 implementations and four declaration-only
files out of 348. The last linked comparison succeeded on each
side, with 17 of 18 first reads matching and the same sign-in alert
on read two. No headless application rebuild was used for this change.

The 348 source hashes and ownership entries matched the original
census. The other 192 first diagnostics stayed the same. All 20
acceptance and rejection cases agreed with Swift 6.4.2 on Linux
ARM64. The native client compared UTF-8 bytes with stock Swift for
five inputs including nil, Unicode and embedded newlines. SwiftPM
passed 246 tests, the reference suites passed 10 and 45, and both
Bazel test targets and the separate worker test passed. Both drivers
passed the correctness harness including independent Wasm execution.

### Stored Boolean records in VisorClient

The Linux ARM64 mixed VisorHeadless build at `a382febf` moves
`SessionStarting.swift` from stock primaries to FTLS. VisorClient
now has six FTLS implementations out of 69. Across the app this
brings the count from 142 to 143 implementations plus the same
four files containing protocol declarations, out of 348. The link
has 206 direct application objects, down from 207. All nine full
modules still come from stock Swift. The five mixed modules retain
Swift 5 language mode.

The original source declares two Bool fields, default arguments and
a static instance. Stock Swift 6.4.2 passes the pair as one 16-bit
value. Its value witnesses report size and stride two, alignment one
and 254 spare values in the first byte. Interface 90 records the
[layout and initializer defaults](Documentation/Architecture.md#two-boolean-fields-on-linux-arm64).

A separate client checks all four combinations, optional nesting,
generic and concrete equality, reflection, mutation and stable storage.
It uses stock and generated interfaces with the FTLS object, plus the
stock control, at `-Onone` and `-O`. The compiler checks passed with
247 SwiftPM tests, 10 inventory and 46 differential tests, two Bazel
tests, the separate compiler worker test and the correctness harness
from both build systems including independent Wasm execution.

Both VisorHeadless builds passed the test run. All 18 first reads, 13
static screens and ten named phases matched. Independent Swift clients
matched 152 outputs, 76 status JSON cases, 43 box and session cases
and four protocol calls. Stock primaries for AgentServer and
ComposeSessionSheet reference the FTLS addressor for `inFolders`.
ComposeSessionSheet also references concrete equality. These references
establish linkage. The separate client exercises the calls directly.

### Direct records with trailing flags

The [direct scalar layout](Documentation/Architecture.md#flags-after-an-optional-double-on-linux-arm64)
supports both unchanged ContainerDisk sources. The version at
`a382febf` is 26 bytes. The version at `d430a27a` adds two Boolean
fields and uses 28 bytes. Both have stride 32 and alignment eight.
Stock Swift 6.4.2 and the FTLS object agreed on 105 and 406 output
lines respectively, using stock and generated interfaces at `-Onone`
and `-O` on Linux ARM64.

A standalone Swift client imported the FTLS interface for 125 files.
A second client used the stock module, the FTLS object and ten stock
primary objects. The first 105 lines matched byte for byte. All 80
JSON round trips passed. Their output differed only in top-level
key order, which stock Swift also leaves unspecified. Sorting those
pairs preserved every byte within each pair and the text following
the object. With deterministic hashing, all 185 lines matched byte
for byte without sorting.

The FTLS interface for the 125 files still lacks a Swift entry point
for the internal `Envelope.json` getter. A stock caller that needs
that symbol cannot link against this object.

SwiftPM passed 248 tests and the reference suites passed 10 and 47.
Both Bazel targets and the separate worker test passed. Both drivers
passed the native and Wasm correctness checks. A stock client also
checked swapped Boolean initializer assignments through static storage
and ordinary calls.

### ContainerDisk in VisorHeadless

At Visor `a382febf`, FTLS now supplies the implementation of
`ContainerDisk.swift`. VisorProtocol reaches 125 of 135 files.
The other ten, including `ContainerDisk+JSON.swift`, still use
stock Swift. The mixed app moves from 143 to 144 implementations
plus the same four descriptor-only files out of 348. The link
drops from 206 to 205 direct application objects. Stock Swift
still emits all nine complete application modules. The five
mixed modules retain Swift 5 language mode.

The stock JSON extension references the FTLS initializer.
`ContainerStatus.swift` references the FTLS type metadata and
Equatable conformance. The JSON getter and failable initializer
used by `ContainerStatus+JSON.swift` still come from stock Swift.
The link audit found no direct references to `warning` or
`isSuspect` in the other objects. The separate clients exercised
both getters.

The stock and mixed builds each passed all four targets. The totals
include skipped tests. Swift Testing reported 54 feature map
cases, 30 chat cases, six message cache cases and five client
protocol cases.
All 18 first reads in the screen sweep matched before phase
selection. The 13 static screens and ten named phases matched as
well. In the separate `model-refused` phase check, stock Swift
showed the waiting state on the first read. The mixed app showed
the initial state once and the same waiting state on the second
read. The two launches are recorded separately in `first-digests.tsv`
and `model.tsv`.
The independent Swift clients also agreed on 152 outputs, 76 status
JSON cases, 43 box and session cases and four protocol calls.

### ContainerBox in VisorHeadless

At Visor `a382febf`, the only file that changed compilers was
`ContainerBox.swift`. FTLS now supplies 126 of 135 VisorProtocol
files and 145 application implementations plus four descriptor-only
files out of 348. The link dropped the stock primary object, taking
the direct application object count from 205 to 204. Stock Swift
still emits all nine modules. All five mixed modules use Swift 5
language mode.

The FTLS object and both headless executables define the initializer,
equality, the folder getter and the three public static methods.
No other direct application object references a ContainerBox symbol.
The independent Swift client calls the initializer, getter, `isName`
and `isSession` directly. The getter calls the static folder helper.
The isolated comparison exercises generic equality as well.

The unchanged `ContainerBox.swift` from Visor `a382febf` also ran in
isolation on Linux ARM64. An independent Swift caller used stock
declarations and stock code, stock declarations and FTLS code,
then the FTLS interface and FTLS code. All three combinations ran
at `-Onone` and `-O`. The six outputs matched byte for byte.
Each contains 731 rows for name and session predicates, 224 rows
for the folder getter, flag and optional Double, and one layout row.
The client checks folder bytes, generic equality including NaN,
copy independence and the default nil argument. Both compilers
reported size 49, stride 56, alignment 8 and field offsets 0, 16,
32 and 40.

Stock and mixed builds each ran **83** tests, skipped **12** and
failed **0**. The 83 passes include 42 feature map, 30 chat, six
message cache and five client protocol tests. The passing names,
skip reasons and 34 parameter rows matched across builds. Swift
Testing includes the 12 skips in its total of 95. The table lists
the skipped feature map checks.

| Skipped check | Why the headless test skips it |
| --- | --- |
| Sessions → Migrate sheet, another computer | The fixture has one computer. It needs a second connected computer that supports migration. |
| Sessions → Archived Sessions | There is no archived session. The fixture does not handle the archive command or swipe. |
| Archived Sessions → Unarchive | The test cannot reach Archived Sessions to swipe a row. |
| Model sheet → All Models | The fixture lists every model, so the sheet omits the link to the full catalog. |
| Session chat → Approval controls | The fixture starts with a pending tool approval. The driver cannot trigger a new request. |
| Session chat → Question sheet | The question is already pending when the fixture opens. The driver cannot trigger its arrival. |
| Session chat → Fork or Branch | The fixture computer opens an empty session instead of a fork. |
| Session chat → Scroll to an incoming row | Headless List exposes no scroll geometry and does not respond to programmatic scrolling or a swipe. |
| Session chat → Subagent | The transcript contains no subagent row. |
| Restore a session → Import | The driver cannot select a file in the system picker. |
| Export a session → Save | The driver cannot choose a destination in the system save panel. |
| File menu → Export or Import | The Isomer host has no menu bar for the driver to operate. |

All 18 first screen reads matched. The 13 static screens and ten
named phases also matched. In the separate launches for Inspector,
model refusal and sign-in, both builds reached the expected states
on the first read. The independent clients matched on 152 general
outputs, 76 status JSON cases, 43 box and session cases and four
protocol calls.

One internal entry point is still missing. FTLS reports that a
stock caller cannot link to `Envelope.json` for this record layout.
The current headless link succeeds without that call.

### Optional String witnesses on Linux ARM64

In a standalone check on Linux ARM64 with Swift 6.4, the original
`AgentProgramChoice.swift` from Visor `a382febf` produced identical
output in six configurations. A stock Swift caller used stock
declarations and code, stock declarations with FTLS code, and
the FTLS interface with FTLS code. Each pair ran at `-Onone` and
`-O`. The 177 lines cover six layout and tag observations, 162
combinations of two optional Strings and a Bool, and nine decoding
cases. The caller also checks equality, independent copies, key path
mutation, generic array updates, type erasure and nested optionals.

The record uses 33 bytes with a stride of 40 and alignment of eight.
Its two Strings start at offsets 0 and 16, and the Bool is at 32.
The object word at byte 8 holds 1, 2 and 3 for the first three
levels of optional absence. The value witness table reports 4,095
spare values before wrapping and 4,092 after three levels.

A separate conversion check used an enum and two records differing
in whether the second String is required. Stock Swift distinguished
failure from a present record in both layouts. FTLS matched the
required-String case and diagnosed the unsupported public failable
initializer in the all-optional String case. A session test checked
that the internal Swift entry point and the diagnostic change together
when the field type changes and when the edit is undone.

SwiftPM ran 251 tests, the inventory suite ran ten and the differential
suite ran 49. All passed with no skips. The native and SwiftSyntax
parsers agreed on the original source. The SwiftPM driver and library
checks also passed, including Node execution of generated Wasm.
Both Bazel test targets passed. The same correctness harness passed
with the Bazel driver, and the toolchain test passed again with
`FTLSCompile` using the persistent worker.

#### VisorServer settings client

At the same Visor pin, `ContainerSettings.swift` stores a dictionary
of `AgentProgramChoice` values. A separate Linux ARM64 link used the
same stock Swift objects for eight unchanged VisorServer source files
and the original `ContainerSettingsTests.swift` suite. One executable
linked all 135 VisorProtocol files from stock Swift. The other used
127 from FTLS and eight stock primary objects. Both used the stock
module declaration. The FTLS object defined all five symbols that
the server object references for the choice type, including its
Equatable, Encodable and Decodable conformances.

Both executables ran eight tests, skipped zero and failed zero.
The suite covers general settings. A separate caller exercised the
program dictionary through `ServerSettings`. At both `-Onone` and
`-O` it compared 98 combinations of current and previous versions
and the keep flag, eight empty or malformed dictionary inputs and
two settings formats. All 108 encoded outputs matched byte for byte.
The caller also checked that changing the admin container preserved
the default container's choices. This exercises the settings subset
in isolation. It adds no files to the VisorHeadless coverage count.

### ContainerBoxes in the protocol module

The original `ContainerBoxes.swift` at Visor `a382febf` now compiles
with FTLS on Linux ARM64. Its initializer uses shared static String
and array defaults. The custom decoder copies a stored default on
a missing or null key. A type mismatch still throws at the original
coding path. The generated coding table refers to the once-initialized
storage by relative address. An older runtime lacks the required
decoder symbol and fails at link time.

The `refusal` getter uses arrays of strings, including a mapped list, a
concatenated loop input, a Set count and predicates on a slice
of split substrings. Standalone tests checked mutation during
iteration, the original indices after dropping the first element
and canonical Unicode equivalence.

With Swift 6.4, the first mixed link used 129 FTLS files and six
stock primary objects. The stock JSON conversion referenced the
FTLS initializer. A Swift caller compared 72 decoder rows including
47 expected type mismatches, and 1,786 validation rows including
291 accepted inputs. It checked duplicate and reserved paths, the
32-item boundary, copies, key paths and JSON round trips. At both
`-Onone` and `-O`, the all-stock, mixed and generated-interface
executables produced identical output.

#### Direct list records and payload enum conversions

VisorProtocol at `a382febf` linked in a separate Linux ARM64
module check with 130 unchanged files compiled by FTLS and five
stock Swift 6.4 primaries. The previous 129-file check still
needed the stock `ContainerBoxes+JSON` object. Removing that
object left two undefined symbols in stock `ServerControls+JSON`.
FTLS now supplies both the internal getter and the failable
initializer as hidden symbols. The stock Settings implementation
read and wrote boxes in 960 cases at both `-Onone` and `-O`.
Each matched the all-stock module. The 72 decoding and 1,786
path-validation cases also matched at both optimization levels
with stock code, mixed code and FTLS with generated declarations.

The five remaining stock files are ContainerAgentProgram,
ContainerStatus, ServerControls and the JSON extensions for
the last two. These checks do not measure VisorHeadless coverage.

SwiftPM ran 263 tests. The inventory suite ran ten and the
differential suite ran 54. All passed. Both parsers agreed on
all 135 original source files. ARM64 and Wasm correctness checks
passed. Checking each of the three remaining primary types
against the 130-file subset stopped at the Identifiable
conformance of `ContainerAgentProgram`, the optional dictionary
of arrays in `ContainerStatus.routes` and the nested public
record `ServerControls.Settings`, respectively. These are the
first diagnostics for those inputs. Further issues may follow.

Both Bazel test targets passed. The Bazel driver passed the same
ARM64 and Wasm correctness checks, and the toolchain test passed
again using the persistent FTLS worker.

### ContainerAgentProgram in the protocol module

On Linux ARM64, FTLS emitted 131 of 135 original VisorProtocol
files together at Visor `a382febf`. A stock Swift client used
the original module and four stock primary objects for
`ContainerStatus`, `ServerControls` and their JSON extensions.
The same client also linked against the FTLS declarations and
object with no stock VisorProtocol code. These are separate
module checks. The application count requires a Bazel link.

For each of 384 inputs the client checked the computed String
identity, optional version, JSON field values and round trip,
legacy agent names, rejection of malformed entries, nil versus
empty arrays and mutation of a copy. Output matched the all-stock
build in both configurations at `-Onone` and `-O`. An independent
record and payload enum matched on 709 outputs per configuration.

The required child now identifies its first required reference
even after an optional String. The parent uses that byte offset
for nested optionals. Interface versions 103 and 104 cover
required managed children and computed getters on these records.
Version 105 adds public static methods with one labeled borrowed
payload enum argument returning an optional array of the owner.
The method leaves the argument with its caller.

SwiftPM passed 264 tests and the ARM64 and Wasm correctness
checks passed. The ten inventory and 54 differential tests
passed with parser agreement on all 135 original sources.

### ContainerStatus in the protocol module

The first diagnostic on `ContainerStatus.routes` was misleading.
A standalone record with the same optional dictionary compiled.
The layout failed earlier on `ContainerDisk?`. Stock Swift on
Linux ARM64 uses byte value 2 in the first Bool for nil. The
optional and its payload both occupy 26 bytes with stride 32.
Interface version 106 records the spare byte for optional scalar
records with a leading Bool, an Int field if present, a
Double? payload and one to three trailing Bool fields. The
child must be omitted from the containing initializer parameters.

At Visor `a382febf`, FTLS emitted both unchanged ContainerStatus
files, reaching 133 of 135 VisorProtocol files in the standalone
check. The mixed client used stock primary objects only for
`ServerControls.swift` and `ServerControls+JSON.swift`. A second
client used the generated interface and no stock protocol objects.
Both matched stock Swift on 320 cases at each of `-Onone` and
`-O`. Checks included five container states, optional disk values,
agent choices, routes, mutations and JSON round trips.

Separate fixtures matched on 640 cases for the disk layout and
768 across six layouts, including flags next to the optional.
SwiftPM ran 265 tests, the inventory suite ran ten and the
differential suite ran 54. All passed, including parser agreement
on all 135 original files. ARM64 and Wasm correctness checks passed.
Both Bazel test targets passed. The Bazel driver passed the
ARM64 and Wasm checks and the persistent worker passed its
toolchain test. The linked VisorHeadless count is unchanged
pending a separate application run.

### All 135 VisorProtocol files in a standalone object

On Linux ARM64 at Visor `a382febf`, a single FTLS invocation took
all 135 original source paths and emitted one VisorProtocol
object plus a textual Swift interface. The two additions were
`ServerControls.swift` and `ServerControls+JSON.swift`. Interfaces
107–109 cover optional direct records holding a String and one or
two String arrays, optional nested records whose spare String
follows integer fields, and static methods that take one or two
Ints and return String?. Stored property symbols preserve each
component of a nested owner.

Three stock Swift clients used the stock module and object as
the control. Each client then used the stock declarations with
the FTLS object, followed by the FTLS interface imported by
stock Swift with the same FTLS object. The two FTLS links used
the FTLS runtime. At both `-Onone` and `-O`, output matched for
384 ServerControls cases, 320 ContainerStatus cases and 384
ContainerAgentProgram cases. The controls client checked nested
settings, box mutations, limits, defaults, rejection of invalid
input and JSON round trips. The 12 FTLS link maps show no
stock VisorProtocol object. No executable had a writable and
executable load segment.

The clients cover a subset of Swift symbols. The stock
object also defines field initialization, default argument and
other compiler helpers absent from the FTLS symbol list. Stock
Swift still compiled each client and imported the declarations.
The VisorHeadless link and module emission require a separate
Bazel audit before counting application coverage.

SwiftPM passed 266 tests. All ten inventory and 54 differential
tests passed, including both parsers on 135 original files.
The ARM64 and Wasm correctness checks passed. A separate record
fixture matched on 1,112 cases per configuration.
Both repository Bazel test targets passed. The Bazel-built
driver passed the same ARM64 and Wasm checks. The toolchain
test passed again with the persistent FTLS worker.

### AgentProgramChoice in VisorHeadless

At Visor `a382febf` on Linux ARM64 with Swift 6.4.2, the Bazel
comparison used the same 1,428 Swift inputs as the ContainerBox run.
Only `AgentProgramChoice.swift` changed compilers. FTLS supplied
127 of 135 VisorProtocol files and **146 implementations plus four
descriptor-only files out of 348** across the app. The stock primary
object left the link, reducing the direct application object count
from 204 to 203. Stock Swift still emitted all nine Visor modules.
The five mixed modules used Swift 5 language mode throughout.

The FTLS VisorProtocol object and both headless executables defined
all seven checked symbols. No other direct application object had an
undefined reference to the type. That leaves calls within the same
object and indirect calls unmeasured. The independent Bazel client
called the initializer and equality function directly in both builds
and matched the standalone client's 177 outputs. Four other clients
matched on 152 general outputs, 76 status JSON cases, 43 box and
session cases and four protocol calls.

Both builds ran **83** tests, skipped **12** and failed **0**.
The 42 feature map, 30 chat, six message cache and five client
protocol passes matched by name. The 34 argument rows and the
[12 skipped checks and reasons](#containerbox-in-visorheadless)
also matched. All 18 first screen reads, 13 static screens and
ten named phases agreed. Separate launches for Inspector, model
refusal and sign-in reached the expected states on their first
reads in both builds.

At this revision the headless link succeeded without the internal
`Envelope.json` entry point. FTLS diagnosed the missing getter.

### Borrowed Envelope getter on Linux ARM64

`Envelope.json` now has a callable entry point in the FTLS
VisorProtocol object. The getter borrows a 457-word receiver.
Reusing outgoing argument and result slots lets it fit in the
wrapper's stack frame. A converting initializer still requires
space for the incoming payload and retains its 248-word limit.
See [wide records](Documentation/Architecture.md#borrowing-wide-records-on-linux-arm64).

The Sessions container used Bazel 9.3.1 and rules_swift's Swift
6.4.2 on Linux ARM64. All configurations used Visor `a382febf`,
the same 1,428 Swift inputs, cache configuration, toolchain and
workspace, with test-result caching disabled. The two stock builds
had identical compile and link commands and byte-identical executables.
Both stock controls agreed on first reads, static screens and phases.

The Envelope build and both stock controls each ran and passed
83 tests, skipped 12 and failed zero. All 34 argument rows and
the [skipped tests and reasons](#containerbox-in-visorheadless)
matched. The 18 first reads, 13 static screens and ten named
phases agreed across all three runs.

The application link retained the AgentProgramChoice source split.
FTLS supplied 127 of 135 VisorProtocol files and 146 implementations
plus four descriptor-only files out of 348 across VisorHeadless.
There were 203 direct application objects. Stock Swift still emitted
all nine binary modules. All five mixed libraries used Swift 5 mode.
No other direct application object referenced the getter. Calls inside
one object and indirect calls are outside that check.

Two stock callers exercised the getter using the actual application
objects. One compiled as a primary file in VisorProtocol. The other
used `@testable import VisorProtocol` with the stock module. Each
linked against the 135 stock objects, then the FTLS object with
eight stock primaries and the FTLS runtime. Both referenced the
getter directly at `-Onone` and `-O`. The 100 results per configuration
matched, covering the required field alone, all fields together,
the remaining 89 fields separately and nine mixed patterns. The
callers check that the local socket is omitted, sort object keys
recursively and preserve array order.

An earlier standalone Swift 6.4 comparison used the same cases.
Its original same-module fixture omitted initializer arguments and
failed to link against stock whole-module output because it referenced
missing default argument generators. That fixture now supplies the
arguments explicitly. The importing caller exercises the defaults.

Disassembly of the application object showed 457 loads, eight integer
and eight floating-point argument registers, and 441 spills. The
all-integer fixture checked offsets at widths 247, 248, 249, 455,
457, 499 and 500. At 500 the final spill reads byte offset 3,992
and writes 3,928. Width 501 was rejected. Separate encoding checks
accept word index 4,095 and reject 4,096 and larger indices.

SwiftPM passed 253 tests. The ten inventory and 49 differential
tests passed, as did both Bazel test targets, the persistent worker
check and ARM64 and Wasm correctness checks with both drivers.

### Whole VisorProtocol in VisorHeadless at a382febf

The [135-file overlay](Documentation/Applications.md#compiling-all-of-visorprotocol)
linked all 135 original VisorProtocol files through FTLS. Compared
with AgentProgramChoice, eight paths changed compiler. They were
`ContainerAgentProgram`, `ContainerDisk+JSON`, and both the record
and JSON files for `ContainerBoxes`, `ContainerStatus` and
`ServerControls`. VisorHeadless went from 146 to **154 linked
implementations plus four descriptor-only files out of 348**.
All 1,428 checked Swift inputs retained their original hashes.

The executable link had 195 direct application objects, down from
203. Its only VisorProtocol input was the FTLS object. The audit
matched every source to a compiler action and every direct object
to both a linker argument and a link input. The worker manifest
matched the original source order. Swift compiled the FTLS textual
interface into a binary module for import. Both MessageCache Swift
actions consumed that module. No stock Swift action compiled
VisorProtocol source. Stock Swift still produced the four mixed
modules from source and compiled the four remaining application
modules. The FTLS runtime, SDK and dependency graph still require
stock Swift. All five affected libraries and the generated
interfaces matched the Linux stock language mode, Swift 5.

The Sessions Linux ARM64 container used Bazel 9.3.1 and the
rules_swift Swift 6.4.2 toolchain. Two stock controls used the same
workspace, source hashes and cache settings as the mixed build.
Test-result caching was disabled. The controls had identical Swift
compile and link commands and byte-identical executables. Each
build ran and passed 83 tests, skipped 12 and failed zero. The
names, 34 argument rows and [skip reasons](#containerbox-in-visorheadless)
matched. All 18 first reads, 13 static screens and ten named phases
matched. No executable had a writable and executable load segment.

The eight files have 14 direct call sites from VisorClient and
VisorUI across four files. The remaining four have direct callers
inside VisorProtocol. Examples of those internal calls appear below.

| Newly linked source | External calls | Target or example internal caller |
| --- | ---: | --- |
| `ContainerAgentProgram.swift` | 1 | `list(json:)` |
| `ContainerStatus.swift` | 11 | Three initializers, two `takesSessions`, two equality calls, one each to `runs`, `route`, `canMove` and `choices` |
| `ContainerStatus+JSON.swift` | 1 | `ContainerStatus.init(json:)` |
| `ServerControls+JSON.swift` | 1 | `ServerControls.init(json:)` |
| `ContainerDisk+JSON.swift` | 0 | Called from `ContainerStatus+JSON.swift` |
| `ContainerBoxes+JSON.swift` | 0 | Called from `ServerControls+JSON.swift` |
| `ContainerBoxes.swift` | 0 | Called from `ContainerBoxes+JSON.swift` |
| `ServerControls.swift` | 0 | Called from `ServerControls+JSON.swift` |

The SHA-256 digests of all 195 objects matched the recorded link
inputs. The audit matched direct branch relocations in the other
194 objects to branch destinations in the linked executable. It
used the FTLS manifest and per-file stock definitions to assign
symbols to source files. It resolved the two equality calls by
address because the operator and the derived function share an
entry point. This counts static call sites. It excludes indirect
calls and does not establish which paths the fixtures exercised.

### Remaining VisorServices files at a382febf

Adding each remaining source separately to the 12 accepted files
gave these first diagnostics. Later requirements are from reading
the sources. These probes add no linked coverage.

| File | First refusal | Also needed |
| --- | --- | --- |
| VisorSocketService | Protocol extension property | Forward an overload to a witness |
| VisorSettingsService | Protocol default with parameters | String witnesses and ordered reads and writes |
| VisorLaunchSettings | Static initialization in an enum | Filter a dictionary by known keys |
| VisorNotificationID | Optional labeled tuple result | Foundation and Swift string splitting |
| VisorSSHService | Enum inheritance | Error conformance and existential result |
| VisorHTTPService | Async default method | Throwing witness calls, closures and slices |
| VisorNotificationHandler | Main-actor class | ARC, observers and stored closures |
| VisorHost | Stored static property | Optional existentials and replacement of shared services |

### Socket protocol defaults

Both parsers accept read-only computed properties in public protocol
extensions. A default must match a local requirement. The Linux ARM64
backend can also forward a shorter argument list to a witness, as in
`VisorSocketService.open(url:headers:)`. It checks that the overload
passes an unchanged prefix and returns the witness result. The
[interface and calling convention](Documentation/Architecture.md#protocol-extension-getters-and-forwarding-on-linux-arm64)
exclude arbitrary receiver calls and async bodies.

A separate Swift 6.4.2 client called through protocol values with
100 URL lengths, alternating empty and populated header dictionaries.
A value conformer inherited both getters and the forwarding method.
A class overrode one getter and the two-argument overload. The
unchanged headless `OfflineSocketService` returned successive IDs
from 1 through 100. Stock and mixed modules agreed on all three
results under both `-Onone` and `-O` client builds. The two synthetic
conformers also agreed through the standalone FTLS textual interface.
This exercise opens no network connection.

In the Linux ARM64 VisorHeadless comparison at `a382febf`, the
[mixed services overlay](Documentation/Applications.md#visorservices-with-explicit-primary-files)
changed the compiler for `VisorSocketService.swift` alone. FTLS went
from 154 to **155 implementations plus four descriptor-only files
out of 348**. It supplied one object for 13 VisorServices files.
Stock Swift compiled seven primaries and emitted the full services
module from all 20 sources. VisorProtocol retained its one FTLS
object and stock interface import. All 1,428 input hashes matched.

The audit checked the digests of 194 direct application objects
against the linker inputs. The manifest, FTLS object, both executables
and three call relocations from the stock `OfflineSocketService` object
agreed on the two getter symbols and `open(url:headers:)`. These
are static call sites. The separate client exercised the calls.

Both Bazel builds used Swift 6.4.2 in Swift 5 mode for the five
affected libraries. Each ran and passed 83 tests, skipped 12 and
failed zero, with test result caching off. Test names, 34 argument
rows and [skip reasons](#containerbox-in-visorheadless) matched.
The 18 first screen reads, 13 static screens and ten named phases
all matched. Neither executable had a writable and executable load
segment.

SwiftPM passed 268 compiler tests, ten inventory tests and 54
differential tests. The parser comparison included protocol
requirements and matched all 159 selected input files. Both Bazel
test targets passed. The SwiftPM and Bazel drivers passed the ARM64
and independent Wasm correctness checks. The toolchain test also
passed with the FTLS persistent worker enabled.

### App declaration order in live screens

The live, shared and snapshot parsers accept the optional `@main`
App before the screen declarations or at the end of the file.
They check the WindowGroup root in either order. The snapshot
compiler also checks the App name against record types, enums,
stored layout properties and view helpers. The wire format is unchanged.

Using Shaker `dc5df977`’s `shared/sample_sources/Counter.swift`,
the SwiftPM snapshot compiler previously refused an appended App
at line 24. With the same App before or after the View, the compiler
now emits identical 1,272-byte Wasm modules. Node instantiated both.
Each returned a write mask of one on each tap and preserved the input
until the host committed the candidate. The three snapshots showed
counts 0, 1 and 2. This checks the Wasm guest independently of Shaker’s
renderer. All 271 compiler tests passed, including order, collision
and incremental recovery cases.

### Immutable root classes on Linux ARM64

The first class provider supports a public final root class with
one public `let`, either an `Int` or a strong reference to a second
class in the same module. Its public initializer consumes one
unlabeled argument and assigns it to the field. FTLS emits native
metadata, an initializer pair, a getter and both destruction entries.
A strong getter returns an owned reference through `swift_retain`.
The destructor calls `swift_release` exactly once for that field.

In the Linux ARM64 test, the two classes are in separate source files
and the owner comes first. A Swift 6 client links against the two
FTLS objects or a stock provider. Each provider works with either
compiler’s declarations at both `-Onone` and `-O`. The test checks
identity, weak references, key paths, dynamic casts and both field
descriptors through Mirror. A child survives the last release of
its owner. Guard, return, throw, break and continue take different
paths through object creation in the **stock client**. The provider
supplies the ownership operations at the call boundary.

The linker wraps `swift_deallocClassInstance` and counts by metadata
address. Each run released exactly 14,291 points and 14,292 boxes.
Two threads each read a shared box 10,000 times. The client binds
the getter symbols explicitly and disables optimization in that loop
so direct loads cannot bypass the generated code. Disassembly confirmed
both getter calls at both optimization levels.

With Swift 6.4.2, eight more client runs passed across the two providers,
two optimization levels and separate address and thread sanitizers.
The controls detected a deliberate use after free and a data race.
Instrumentation covered the clients and the stock provider. The raw
FTLS instructions rely on the ABI checks and lifetime counts.

Class-bearing interfaces use version 112. The edit tests check
per-file symbols, interface validation, a removed dependency and
recovery. Mutable storage, user deinitializers, inheritance and
class-valued expressions in FTLS function bodies remain unsupported.
VisorNotificationHandler still needs mutable storage, isolation
and callbacks. This is standalone evidence.
The last measured VisorHeadless link remains at 155 implementations
and four descriptor-only files out of 348.

SwiftPM passed 273 compiler tests, ten inventory tests and 55
differential tests, including matches on all 159 selected original
sources. Both Bazel targets passed and the toolchain test passed
again with the persistent worker. The SwiftPM and Bazel drivers
passed the ARM64 and independent Wasm checks. Both also passed the
explicit getter test with all eight combinations of declarations,
provider objects and optimization level.

A separate three-level ownership probe matched all 34 exported
symbols. Each of the eight combinations verified 1,025 chains by
weak reference, keeping the leaf alive after both owners died.
In a stock mutable-field control at both optimization levels,
overlapping writes across modules trapped. Sequential writes after
a thrown edit succeeded. FTLS refused the mutable field at line 2.

### Borrowed parameters and owned class returns

FTLS now lowers calls that borrow an immutable class instance and
return an owned instance on Linux ARM64. A return can reuse the input,
read a strong field or make a new instance. The compiler retains a
borrowed result and transfers a new one. Initializer arguments are
evaluated before allocation. The error path cleans up only the values
initialized so far. The first throwing functions return one class
reference and can throw a caller-supplied `any Error` or propagate a
throwing call with `try`. Interfaces with these functions use version
113 and record the module defining each class.

The client object is fixed for each optimization level. Both providers
run the same eleven paths, including a guard, an early throw between
two initializations, an initializer argument that throws, break and
continue, and a caller that releases its reference on another thread
immediately after return. The returned object survived all 64 thread
handoffs in each run.

| Provider | Mode | Allocations | Retains | Releases | Deallocations |
| --- | --- | ---: | ---: | ---: | ---: |
| Swift 6.4.2 | `-Onone` | 28,064 | 27,318 | 55,382 | 28,064 |
| FTLS | `-Onone` | 28,064 | 23,320 | 51,384 | 28,064 |
| Swift 6.4.2 | `-O` | 20,064 | 7,126 | 27,190 | 20,064 |
| FTLS | `-O` | 28,064 | 13,128 | 41,192 | 28,064 |

The probe wraps runtime calls for the two test classes. Allocations
plus retains equal releases on every path. Direct forwarding, choosing
a borrowed or a new result, throwing between allocations and thread
handoff agree exactly at both levels. Internal work differs. Optimized
stock Swift removes six temporary points per loop and an intermediate
box in each nested call. FTLS constructs and releases each one.

The probe overwrites the payload at destruction and delays reuse for
64 objects. Separate controls detect a stale read made through the
provider, a late release and a write after destruction. The branch
and cleanup instructions under test are generated by FTLS itself.
This adds no Visor file to the linked count. Mutable fields, explicit
deinitializers and stored closures still block application work.

In a separate cross-module test the FTLS caller imported the same
interface and ran against stock and FTLS objects at both levels.
Each combination passed 2,048 success and failure pairs. Eight
sanitized client runs reproduced the per-path ownership counts.
Both positive controls fired. The sanitizers cover stock-generated
code, and the delayed reclamation probe also checks the generated
ARM64 calls. SwiftPM passed 274 compiler tests, ten inventory tests
and 56 differential tests, including all 159 selected original files.
Both Bazel targets and the persistent worker passed. Both drivers
passed the ARM64 and independent Wasm checks.

### Mutable root class properties on Linux ARM64

A public final class can now store a single public var of type Int
or a strong reference to another supported class. Both parsers
preserve mutability. Module version 114 carries it across files and
modules. Immutable declarations retain the previous encoding.

The setter consumes its argument, installs it and releases the old
value. A strong getter retains the result inside the access scope.
Both use tracked runtime access checks. A stock Swift caller can
also borrow the address through the modify coroutine. The caller
supplies the access buffer, and both completion and unwind end
the access. FTLS can assign directly to a field of a local reference
or parameter. It still refuses compound property assignments,
observers, private setters and general inout calls on these fields.

Swift 6.4.2 clients using a fixed layout accessed the fields directly.
The cross-module test therefore imports a library-evolution interface
and checks the caller's undefined symbols for getters, setters and
modify accessors. The same stock caller and FTLS helper ran against
both providers at -Onone and -O. Each combination passed assignment,
self-aliasing, swaps, replacement with weak lifetime checks and
sequential access after a thrown edit. All 24 accessor overlaps aborted with
the expected read or modification conflict. They include FTLS setters
called from stock and FTLS code calling stock setters. A separate fixed-layout check
against the FTLS provider trapped on 16 direct accesses using stock
clients compiled against either interface at both levels. Those clients
imported swift_beginAccess and no property accessor symbols.

The ownership suite now covers 19 paths. It checks throws inside a
conditional arm and a short-circuit expression, and a throwing second
argument with an owned first argument. It also checks both skipped
calls. Each provider balanced all 19 paths at both levels. FTLS
allocated and destroyed 52,064 instances per run. Stock Swift did
the same at -Onone and used 40,064 at -O.

This is a cross-module compiler test. The last linked VisorHeadless
count stays at 155 implementations and four descriptor-only files
out of 348. User deinitializers and stored callbacks remain unsupported.

SwiftPM passed 275 compiler tests, ten inventory tests and 57
differential tests, including all 159 selected original files. Both
Bazel targets, the persistent worker and the independent ARM64 and
Wasm checks with both drivers passed.

### User deinitializers on Linux ARM64

Both parsers lower a synchronous deinit after the initializer of a
supported final class. The destroying entry calls a hidden body in the
class's own object with borrowed self, then releases the current strong
field. Early returns rejoin the same cleanup path. A deinitializer can
read stored properties explicitly or implicitly. Passing self as a
value, isolated deinit, stored callbacks and inheritance remain unsupported.

The strong setter now installs the new value, ends its tracked access
and releases the previous owner. In a Swift 6.4.2 library-evolution
client the old value's deinit read the new value through a global.
Stock -Onone releases inside the tracked access and aborts. Stock -O
uses an instantaneous check and reads the replacement. FTLS follows
the latter behavior at both levels. The ordinary overlapping accesses
from the previous test still abort.

Each stock and FTLS provider passed 12,288 lifetime checks per level,
covering a normal exit, early return and cascading release. A separate
module call recorded the final value while the object was live. Stock
Swift can eliminate a dead final store at -O. Three separately emitted
FTLS objects also passed with the client compiled against either
interface. A 128-object chain released in order. Adjacent observer stack
frames were 240 bytes apart with FTLS, 272 with stock -Onone and 224
with stock -O in this Linux ARM64 probe.

In 64 thread handoffs per combination, the releasing thread executed
deinit. A callback temporarily retained and released the object.
Holding that reference past deinit triggered the runtime's non-zero
retain count abort for both providers. These tests exercise the
runtime through a stock client. FTLS does not lower weak storage.

The first optimized stock client promoted the root to stack storage.
LeakSanitizer reported one 32-byte weak-reference allocation per round
with both providers. A non-inlined factory kept the root on the heap,
confirmed in emitted IR. All eight address and thread sanitizer runs
then passed without suppression. The sanitizers instrument stock
code. Positive controls detected the deliberate race and stale read.

The linked VisorHeadless count remains 155 implementations and four
descriptor-only files out of 348. The application still needs final
methods, more stored fields, callbacks and main-actor isolation.

SwiftPM passed 276 compiler tests, ten inventory tests and 58
differential tests including all 159 selected files. Both Bazel tests,
the persistent worker and independent ARM64 and Wasm checks using
both drivers passed.

### Final instance methods on Linux ARM64

The compiler accepts public synchronous instance methods in a final
root class after the initializer. A method can use implicit or explicit
self, update stored fields and return an owned class reference. Both
parsers agree. Module interface version 115 ties a method to its
declaring class. Stock clients derive its symbol from the declaration.

Each method receives borrowed self in x20, leaving x0 through x7 for
ordinary integer arguments. The caller preserves its own x20 around
the call. A separate ARM64 caller verified that a sentinel survived
a nested call and that a leaf method received all eight arguments.
All eight combinations of helper, provider and optimization level
passed. The public method symbols matched Swift 6.4.2.

Two module interfaces, two helper implementations, two providers and
two optimization levels gave 16 combinations. Each ran 4,096 rounds
covering labels, Void and Bool, nested calls, returning self or another
object, replacing a strong field, aliases and weak lifetime checks.
SwiftPM passed 277 compiler tests, ten inventory tests and 59 differential
tests including all 159 selected original files. Both Bazel tests and
the persistent worker passed. Both drivers passed the ARM64 and
independent Wasm checks.

At Visor a382febf, SwiftSyntax found 28 final classes in 27 declaration
files. Including same-module extensions, 27 classes have instance methods,
22 have multiple stored fields and 21 have both. Six have one field, but
none uses the current Int or same-module strong field layout. This leaves
the linked count at 155 implementations plus four descriptor-only files
out of 348. Labeled initialization and multiple fields come next.
Overloaded or throwing methods, isolation and async remain unsupported.

### Class storage and labeled initialization on Linux ARM64

Final root classes can store one to eight public Int or strong reference
properties, with references to other classes in the same module. Each
parameter must initialize exactly one field of the same type through a
direct assignment to self. Both parsers validate that mapping. The call
evaluates arguments in source order and keeps earlier owners live for
cleanup if a later argument throws. The initializing and allocating
entries store the arguments at their declared field offsets. Reflection,
accessors and destruction use the same declaration order.

Module interface 116 carries labels and the field mapping. The original
one-field unlabeled form keeps its prior representation. Tests reject
missing, repeated and out-of-range fields, wrong labels and corrupt
interfaces. Changing only the assignments in an incremental session
produced the same bytes as a fresh build.

All 16 combinations of stock and FTLS interfaces, providers and helpers
at -Onone and -O passed 4,096 rounds each. The public symbol lists agreed.
The checks cover eight arguments in reverse storage order, mixed Int and
reference fields, Mirror, disjoint inout accesses, a later throwing argument,
aliases and weak lifetimes. SwiftPM passed 278 compiler tests, ten inventory
tests and 60 differential tests including 159 original sources. Both
Bazel tests, the worker and both drivers' ARM64 and Wasm checks passed.

At Visor a382febf, all 27 class declaration files still fail individually.
Of these, 21 contain a MainActor class, 15 an async instance method when
including extensions, and 12 both. Nine have actor isolation without
async instance methods. VisorNotificationHandler is the next target.
VisorServices already uses mixed compilation and FTLS supplies its
NotificationTarget. The handler needs synchronous MainActor isolation,
static and default initialization, String and optional storage, restricted
setters, dictionary lookups, record fields, optional closures and didSet.
These probes leave the last audited link at 155 implementations and
four descriptor-only files out of 348.

### Synchronous MainActor classes on Linux ARM64

Both parsers accept @MainActor on supported public final root classes.
The constructor, mutable storage and methods require the main actor.
A nonisolated function can read immutable Sendable storage in its own
module. For these classes that means Int or another main-actor class.
A read through that reference checks each access separately. A client
in a different module must be isolated even to read the immutable field.
Module interface 117 records the actor on the class and the generated
Swift declaration names _Concurrency.MainActor. The class does not
change the call ABI and these synchronous methods never hop executors.
User deinitializers on isolated classes, imported class extensions and
unresolved or shadowed attributes remain unsupported.

Swift 6.4.2 accepted the local immutable Int read. Both compilers refused
construction, method calls, mutable reads and writes from nonisolated
callers, plus the immutable read from another module. Stock clients
repeated those checks with each interface. Across both interfaces,
both helpers, both providers and two optimization levels, 16 combinations
ran 4,096 rounds each. The isolation-only edit test checks a dependent
file and recovery. SwiftPM passed 282 compiler tests, ten inventory and
61 differential tests, including 159 original sources. Both Bazel tests,
the worker and independent ARM64 and Wasm checks with both drivers passed.

In the unchanged VisorNotificationHandler at a382febf the first diagnostic
is now at line 7, column 12 on static storage for shared. The class also
needs default initialization, String and optional storage, restricted
setters, private fields, NotificationTarget, dictionary operations,
callbacks and didSet. This standalone check leaves the audited link at
155 implementations plus four descriptor-only files of 348.

### Stored integer defaults on Linux ARM64

In supported final classes a public stored let or var may specify a
signed decimal Int literal, including Int.min and Int.max. The type can
be explicit or inferred. Both parsers check that every other field is
assigned exactly once from a matching initializer parameter. Explicit
public init() works when all fields have defaults. A parameter cannot
replace a default yet. Computed defaults, expressions, unsupported
literal forms and overflows are refused.

Both initializer entry points use declaration offsets for defaults
and the parameter map for other fields. Each default also has its Swift
property initializer symbol. Interface 119 validates this partition
before lowering. The constructor with no parameters preserves all
ordinary argument registers for the allocator's use. A default-only
edit changes the generated object and matches a fresh compile. A
rejected edit followed by restoring the source restores the object.

At both optimization levels the public symbols matched Swift 6.4.2.
All 16 combinations of stock and FTLS provider, helper and interface
passed 4,096 rounds each, including independent allocations, reordered
reference parameters, extreme literals, mutation and reflection.
SwiftPM passed 283 compiler tests, ten inventory and 62 differential
tests including all 159 selected sources. Both Bazel tests, the
worker and the ARM64 and Wasm checks with both drivers passed.

VisorNotificationHandler still stops at its static shared instance
at 7:12. It also needs String and optional storage, visibility rules,
record fields, callbacks, didSet and dictionary access. These are
compiler probes. The last verified VisorHeadless link remains 155
implementations and four descriptor-only files out of 348.

### Shared MainActor class instances on Linux ARM64

Both parsers accept up to eight public static let instances of the
enclosing final MainActor class, initialized by its public init().
Each has its own once token and retained reference. An addressor and
an owning getter share that storage. Interface 120 carries the names,
rejects unsupported layouts and checks isolation at imported reads.

Swift 6.4.2 and FTLS exported the same public symbols at -Onone and -O.
All 16 provider, access and interface combinations passed 4,096 rounds
each, checking shared identity, distinct instances, mutation, weak
lifetime and independent allocations. Both drivers reject nonisolated
access. SwiftPM passed 284 compiler, ten inventory and 63 differential
tests with 159/159 selected sources. Both Bazel tests, the persistent
worker and both drivers’ ARM64 and Wasm checks passed.

The unchanged VisorNotificationHandler advances from the shared
property at 7:12 to private(set) at 10:12. The optional String, setter
access, notification records, callbacks, didSet and dictionary reads
still need work. No new application file is counted from this probe.

### VisorLaunchSettings in VisorHeadless

The [mixed services overlay](Documentation/Applications.md#visorservices-with-explicit-primary-files)
moved only `VisorLaunchSettings.swift` from stock Swift to FTLS.
At Visor `a382febf`, that raises Linux ARM64 coverage from 155 to
**156 implementations plus four descriptor-only files out of 348**.
The FTLS services object covers ten implementations and four
descriptors. Stock Swift compiled the other six primaries and
emitted VisorServices from all 20 files. It still emits all nine
binary modules, including the import of the FTLS VisorProtocol
interface. All 135 protocol implementations remain in one FTLS object.

All 1,428 inputs matched. The execution log verified the hashes of
193 application objects passed to the linker. Both executable images,
the services object and its manifest agree on the keys and prefix
getters and `values(in:prefix:)`. The stock LaunchSettingsService
object directly calls the FTLS function. Neither image has a writable
and executable load segment.

The stock and mixed builds each ran and passed 83 tests, skipped 12
and failed zero. Names, 34 argument rows and the [12 skip reasons](#containerbox-in-visorheadless)
matched. Both used Swift 6.4.2 in Swift 5 mode for the five affected
libraries. All 18 first reads, 13 static screens and ten named phases
matched with test caching disabled.

Interface 118 adds stored string arrays and string dictionaries
for the supported Linux ARM64 subset. A stock client called the
unchanged launch settings source through both interfaces at -Onone
and -O. All eight combinations of interface, provider and optimization
level matched across 512 dictionaries each. The checks cover repeated
reads, copy-on-write, unknown names, empty values, Unicode and four
prefixes, including the headless client's empty prefix.

SwiftPM passed 285 compiler, ten inventory and 64 differential tests
with all 160 selected source files matching. Both Bazel tests, the
persistent worker and ARM64 and Wasm checks with both drivers passed.

### Resolved Swift package targets in one Wasm image

A host can supply a library product, target dependencies and Swift
source files to [WasmPackageSession](README.md#link-a-swift-package-in-memory).
FTLS checks imports against the direct dependencies, compiles the
reachable targets and emits one Wasm module in memory. Only the root
module's public functions are exported. The first supported boundary
is a nonthrowing scalar function without overloads or public default
arguments. The host resolves the manifest and supplies the sources.

The two-target ScoreKit fixture matched separately compiled stock
Swift modules in Node at four inputs for the initial graph, a body
edit, a function index change and restoration. With optimization
both enabled and disabled, all eight incremental images exactly
matched fresh builds and had no imports. A separate call budget
test trapped at four and succeeded at five on two consecutive
calls to the same instance. Unit tests also cover graph and import
errors, reuse, source identity and recovery after a rejected edit.

SwiftPM passed 291 tests. Both Bazel tests passed and the toolchain
test passed again with the persistent worker. The stock compiler
still builds FTLS itself.

### Compiler bootstrap baseline

The Wasm-hosted compiler is built by stock Swift. With the sources
from the [launch settings change](#visorlaunchsettings-in-visorheadless),
FTLS could not compile either of its two modules for Linux ARM64 or
Wasm. Both targets stopped on the SourceParser conformance of
ConditionalParser in FTLSCore and the UInt32 raw type of Condition
in FTLS. Neither build produced a second compiler.

An isolated check of each of the nine FTLSCore files found four
first diagnostics at SourceParser conformances, two at trailing
closures passed to withUTF8, one at ~Copyable, one at guard var
and one at an enum declaration. Two of the 47 FTLS files stopped
at CompilerPlugin conformances. Isolated checks omit sibling
declarations. Use them to locate syntax and type-checking work,
then verify progress with whole modules.

### Record equality with a stock Swift provider

A reverse link check reproduced an existing failure on the compiler
sources from `43311bd5`. At both -Onone and -O, a stock Swift consumer
of an FTLS interface asked for an explicit equality operator when
the provider had synthesized a different entry point. Both links
failed. The interface now names the synthesized witness for ordinary
records. For the supported String-backed RawRepresentable case it
leaves equality and hashing to the standard library.

Stock Swift 5 and 6 language modes exercised both providers and
both interfaces at both optimization levels. The checks include
direct and indirect records, generic dispatch, hashing, set
membership and the original notification identifier. The interface
fix left its emitted object byte-identical in both modes.

### VisorNotificationID in VisorHeadless

The [mixed services overlay](Documentation/Applications.md#visorservices-with-explicit-primary-files)
moved only `VisorNotificationID.swift` from stock Swift to FTLS.
Linux ARM64 VisorHeadless at `a382febf` now links **157 implementations
plus four descriptor-only files out of 348**, up from 156 plus four.
VisorServices has eleven FTLS implementations, four descriptor-only
files and five stock primaries. Stock Swift still emits all nine binary
modules. All 135 VisorProtocol implementations remain in one FTLS object.

All 1,428 source files matched and the execution log confirmed the
hashes of 192 application objects. Two relocations from the stock
AgentServerConnection object reach the initializer and raw value getter.
Disassembly linked each ABI entry point to its FTLS implementation.
Neither image has a writable and executable load segment.

The stock and mixed builds each ran and passed 83 tests, skipped 12
and failed zero. Names, 34 argument rows and [all skip reasons](#containerbox-in-visorheadless)
matched. All 18 first reads, 13 static screens and ten named phases
matched. These checks alone do not exercise notification delivery.

Interface 121 supports the optional named pair of Strings returned
by the parser. A separate stock client exercised the unchanged ID
source with both interfaces and providers at -Onone and -O. All eight
combinations matched 960 rows each, including empty components, URLs,
Unicode, long values, U+001E and earlier slash-separated identifiers.

SwiftPM passed 286 compiler, ten inventory and 65 differential tests.
Both parsers matched all 161 selected sources. Both Bazel tests,
the persistent worker and ARM64 and Wasm checks with both drivers passed.

### Linked VisorSettingsService

The mixed VisorHeadless build on Linux ARM64 at `a382febf` moved only
`VisorSettingsService.swift`. FTLS coverage rose from 157 to **158
implementations plus four descriptor-only files out of 348**. This
includes twelve implementations and four descriptor-only files in
VisorServices. Four service primaries and all nine binary Swift
modules still used stock Swift.

The application link used 191 verified object digests. All 1,428
Swift inputs matched. The executable and service object contained the
four protocol extension methods. Relocations in the stock VisorStore,
AgentServerRecord and VisorAgentServer+SSH objects identified calls
to both `kept(key:)` and `setKept(key:value:)`. Neither executable
contained a writable and executable load segment.

The stock and mixed builds each ran and passed 83 tests, skipped 12
and failed zero. The names, 34 argument rows and [12 skip reasons](#containerbox-in-visorheadless)
matched. All 18 first reads, 13 static screens and ten named phases
matched. The real system keychain was outside this check.

Interface 122 supports the synchronous String requirements and
extension calls used by the settings service. A separate client
called the unchanged service with a struct using the defaults and
a class overriding the secret operations. Eight combinations of
provider, interface and optimization level matched the stock
client's 2,000 rows each. The cases cover migration, rejected
writes, Unicode and when the earlier copy is cleared.

SwiftPM passed 287 compiler, ten inventory and 65 differential tests.
Both parsers matched all 162 selected files. Both Bazel tests and the
persistent worker passed. Both drivers passed the ARM64 and Wasm
checks. These results precede integration with the package API.

### VisorSSHService and synthesized error equality

At Visor `a382febf`, the next mixed Linux ARM64 VisorHeadless link
moved only `VisorSSHService.swift`. Of 348 application files, FTLS
now supplied 158 with implementations already counted above, **one
more with synthesized code**, and four descriptor-only files. Of
20 VisorServices files, twelve had previous implementations, one
supplied synthesized code and four supplied descriptors alone. The
three remaining primary inputs were VisorHTTPService, VisorHost and
VisorNotificationHandler. Stock Swift still emitted all nine binary
modules and linked the executable.

The SSH source declares two protocols and a public Error enum.
Its manifest lists no user function bodies. The object and executable
contained all ten public definitions selected from the stock link,
including synthesized equality for `VisorSSHError`. The stock
VisorAgentServer+SSH object referenced its metadata. This verifies
the boundary. It does not exercise an SSH connection or implement
the async requirements.

All 1,428 Swift inputs and 190 linked application object digests
were verified. Each build ran 83 tests, passed 83, skipped 12 and
failed zero. Names, 34 argument rows and [skip reasons](#containerbox-in-visorheadless)
matched. So did 18 first reads, 13 static screens and ten named phases.
Neither executable had a writable and executable load segment.

Interface 125 describes the supported Linux Error layout with
one String payload case and empty cases. A separate client exercises
copying, throwing, catching, equality and calls through existential
protocol results. SwiftPM passed 294 compiler, ten inventory and 66
differential tests. Both parsers matched 163 of 163 selected files.
Both Bazel tests, the persistent worker, both correctness drivers
and the Wasm package checks passed.

### Character slices and borrowed errors

The Linux ARM64 backend can search an array of Characters for a
marker, start a slice at an offset, and consume a prefix. ArraySlice
keeps the original Character indices. Substring uses offsets in UTF-8.
The two index spaces stay distinct for text containing multibyte or
combined characters.

Interface 128 admits synchronous protocol defaults taking a borrowed
`Error` or `any Error` and returning `Int?` or `String?`. Interpolating
the error uses the runtime's description of the original value.
The compiler refuses an escaping error value or an unsupported
requirement. The stock client checks an override as well as calls
through the default witnesses. These operations prepare the two
error accessors in VisorHTTPService. Its async default still keeps
the source on stock Swift at this step. The linked count remains
159 implementations (one synthesized) plus four descriptor-only
files of 348.

### SwiftUI snapshots from resolved Wasm packages

A `.snapshotView` product accepts an `@main` App and one root View.
The App can precede or follow the View or occupy its own file. A read-only
root uses zero state slots. A trailing `#Preview` must construct the same
scene. The compiler checks this syntax without loading a macro plugin.

A button can call a public unary function from a directly imported Swift
library. The compiler links all selected functions into one Wasm module
in memory. The host sees the existing snapshot exports. A helper edit can
reuse the screen. Inserting an earlier function moves downstream call
indices, so the tests compare the resulting guest with a fresh build.
Hidden functions also count toward the 256-function limit and share
the action's fuel budget.

On Linux ARM64, SwiftPM passed 303 compiler, ten inventory and 68
differential tests. Both parsers matched all 163 selected originals.
Both Bazel test targets, the compiler worker and the SwiftPM and Bazel
correctness drivers passed. The scalar package matched stock
Swift. Independent Wasm execution checked the snapshot through two taps,
a library edit, a rejected edit and a fuel trap. The host carried the
state to the replacement guest. These checks use resolved
source targets. General package manifests, SwiftUI macro expansion and
arbitrary view composition remain open.

### A SwiftUI package in a browser Worker

An FTLS compiler running in Wasm now accepts a resolved SwiftUI executable
and links its libraries directly in memory. The Worker retains one package
session. A library edit updates its source. A changed path, checker
or fuel limit creates a new session. The
host retains the running screen when a source edit fails.

The optimized Worker passed its Chromium suite, including independent
guest execution, a graph of 32 targets, diagnostics, a zero-fuel trap,
and a Fast inference example rejected again in Explicit. A separate
native and Chromium comparison produced identical guest bytes for a
read-only App and a two-target counter. Both guests had no imports.
The host rendered the first, then tapped the second through 0, 1 and 2.
Changing the library increment to 3 preserved 2. A tap produced 5, an
invalid edit kept the old button active through 8, and restoring the
original rule produced 9. This checks resolved source graphs. The
Worker still needs a host to select a product from Package.swift.

### VisorHTTPService defaults

The Linux ARM64 VisorHeadless link at Visor `a382febf` moved only
`VisorHTTPService.swift`. FTLS now supplied 160 implementations
(including one synthesized) and four descriptor-only files out of
348. VisorServices had 18 of 20 files. The remaining primary inputs
were VisorHost and VisorNotificationHandler. Stock Swift still
emitted all nine binary modules and linked the executable.

All seven selected stock definitions appeared in the FTLS object
and the mixed executable. The stock OfflineHTTPService object
referenced the four defaults and the async function descriptor.
The defaults parse the first HTTP marker in an error, select a
header in dictionary iteration order and forward the bearer token
through a protocol witness. The reset default does nothing.

Interface 130 covers a nonisolated async throwing protocol default
that returns the String result of a single awaited overload.
Synchronous preparation may precede the call. Separate stock callers
checked success, thrown error identity, cancellation and override
dispatch across suspension. The comparison used test witnesses
without making network requests. Other suspension shapes and
general actor lowering remain open.

All 1,428 Swift inputs and 189 linked application object digests
were verified. Each build ran 83 tests, passed 83, skipped 12 and
failed zero. Names, 34 argument rows and [skip reasons](#containerbox-in-visorheadless)
matched. The first read matched on 12 of 18 fixtures. The original
comparison stopped at `calls`. Checking all 18 individually found a
second difference at `inspector-container`. On initial reads, `chat`,
`inspector`, `model-refused` and `turn` also differed. The differences
were transcript loading, the arrival of an approval prompt and the
transition from Send to Stop as the turn began.

The initial settled check required an approval label. That label
can also appear before the inspector and refusal sheets open.
A second check of the same binaries required the original message
and 1,500 calls in the long transcript, approval in chat, the About
sheet on both inspectors and the refusal note in the model sheet.
Each state produced two consecutive identical full responses and
matched across binaries. All six turn stages matched in both orders.
Six stock launches per fixture reproduced both original responses for
`calls` and `turn`.
In a separate quiet slot, the first full response matched on all six
affected fixtures. One fresh stock and one fresh mixed process ran per
fixture, alternating which launched first. No retry or settling was used.
The earlier mixed first reads for `chat` and `inspector-container` have
no exact same-fixture stock match in these controls. The quiet check
does not resolve those two differences.
Neither executable had a writable and executable load segment.

SwiftPM passed 305 compiler, ten inventory and 70 differential tests.
Both parsers matched 164 of 164 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed. A separate stock and mixed rebuild produced
the same two executable hashes and the same per-test results.

### Stored class strings and restricted setters

On Linux ARM64, a final class can store `String` and `String?`.
The generated accessor retains the replacement before dropping the
previous value. The setter ends its exclusive access before releasing
the old owner. The module interface preserves a get-only view for
clients of a public field with a private setter. Stock clients also
exercise offsets of fields that follow the restricted field.

The separate class, helper and main modules exercised reads, writes,
method calls and clears across both sets of headers. The Swift 6
method fixture ran 4,096 iterations for each combination of headers,
helper and provider under `-Onone` and `-O`.

SwiftPM passed 308 compiler, ten inventory and 72 differential tests.
The parsers agreed on all 164 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed. Re-emitting all five existing FTLS objects
and their five interfaces reproduced all ten files byte for byte.
The last linked VisorHeadless count stays at 160 implementations
(including one synthesized) and four descriptor-only files out of
348. This change did not move an application source or rerun the app.

### Stored class callbacks

On Linux ARM64 a final class can store and call an optional
`(() -> Void)?`. The getter keeps the closure context alive during
a call, including when the closure clears its own property. Swift
native reference counting manages this context separately from
the bridge operations used for strings. General closure construction
and arbitrary argument signatures are still outside this subset.

The Swift 6 fixture exercised a nil callback, a self-clearing callback,
a replacement, weak references and captured values. It ran 4,096
iterations for each of the eight combinations of headers, helper and
provider under both `-Onone` and `-O`.

SwiftPM passed 309 compiler, ten inventory and 73 differential tests.
The parsers agreed on all 164 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed. Re-emitting all five existing FTLS objects
and their five interfaces reproduced all ten files byte for byte.
The last linked VisorHeadless count stays at 160 implementations
(including one synthesized) and four descriptor-only files out of
348. This change did not move an application source or rerun the app.

### Optional record class storage

On Linux ARM64 a final class can store an optional public record
defined in the same module with two stored strings. Instances start
at nil. Copies retain both strings, including when the source field
is cleared and when an object holding the only other copy is freed.
Other optional record layouts receive a diagnostic.

The Swift 6 fixture assigned and cleared two destinations between
integer fields. It checked nil and non-nil reads, multibyte strings,
helper calls and object destruction across 4,096 iterations for each
of eight combinations of headers, helper and provider under both
`-Onone` and `-O`.

SwiftPM passed 310 compiler, ten inventory and 74 differential tests.
The parsers agreed on all 164 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed. Re-emitting all five existing FTLS objects
and their five interfaces reproduced all ten files byte for byte.
The last linked VisorHeadless count stays at 160 implementations
(including one synthesized) and four descriptor-only files out of
348. This change did not move an application source or rerun the app.

### Linked VisorNotificationHandler

VisorNotificationHandler.swift is the nineteenth VisorServices file
in the FTLS object. Its main-actor callback accepts a two-String
record. Assigning the callback delivers a pending value after
clearing it. A reentrant callback therefore cannot deliver that
same pending value again. This implements a restricted observer
pattern. Other observer bodies still receive a diagnostic.

The separate Swift 6 observer fixture exercised dictionary lookup,
matching, callback replacement and clearing, including writeback
through an inout argument. It ran 4,096 iterations for each combination
of stock and FTLS headers, helper and provider under both `-Onone`
and `-O`.

At Visor `a382febf`, the Linux ARM64 VisorHeadless link moved from
160 to 161 implementation files (including one synthesized), plus
four descriptor-only files out of 348. All 49 non-private strong
definitions checked against stock appeared in the FTLS object and
the executable. The stock VisorStore object references the shared
instance and onOpen setter. FTLS uses five hidden symbols for the
private pending field. Its private name does not match stock's
file-specific discriminator. VisorHost is the sole remaining
VisorServices primary. Stock Swift still emitted all nine binary
modules and linked the application.

All 18 first responses matched. The 11 static screens and 12 named
phases matched across the 18 fixtures. The approval message can be
transient. The later settled checks also require the refusal note
and both About sheets. The rebuild reproduced both executable hashes
and all 188 direct application object hashes from the screened run.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 314 compiler, ten inventory and 78 differential tests.
The parsers agreed on all 165 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### All VisorServices implementations on FTLS

VisorHost.swift completes the service module. FTLS now owns the
main-actor service slots and the install function, including optional
protocol values and default arguments. The mixed build linked one
FTLS object for each of VisorProtocol (135 files) and VisorServices
(20 files). An independent check of actual linker inputs found
no stock implementation object or library for either module.

Linux standalone imports use the registered Swift frontend to
serialize the public interface with its own module flags. Enabling
library evolution during import made a stock conformer reference
requirement descriptors and dispatch thunks absent from the original
fixed-layout ABI. The toolchain test covers a conformer in a separate
consumer module. This path requires SDK-only imports.

At Visor `a382febf`, Linux ARM64 VisorHeadless moved from 161 to
162 implementations (one synthesized) and four descriptor-only
files out of 348. All 88 checked VisorHost definitions were
present in the FTLS object and the linked executable, including the
57 entries in its source manifest. App calls the installer and
VisorStore references the service slots. Stock Swift still emitted
all nine binary modules and performed the final link.

The first responses matched for 17 of 18 fixtures. The sign-in-code
fixture produced different initial screens. The settled comparisons
matched for all 18 fixtures, including 12 named phases. The rebuild
reproduced both executable hashes and all 187 direct application
object hashes from the screened run.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 316 compiler, ten inventory and 80 differential tests.
The parsers agreed on all 166 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Temporary interface caches and sign-in verification

Each Linux SwiftCompileFTLSInterface action now creates a separate
temporary module cache and removes it on exit. Bazel previously declared
two outputs, the binary Swift module and a module-cache directory. Its
SDK intermediates were specific to that invocation and no downstream
action consumed the directory. The binary Swift module is now the only
output. Separate targets already used separate cache directories.

At Visor `a382febf` on Linux ARM64, one clean Bazel build of
VisorServices per variant took 103.049 s before and 105.403 s after. Each
used four jobs and a fresh output base with no disk or remote action
cache. Repository downloads were cached. Both builds included
compiling the FTLS tool. The one-minute machine load at the start
was 15.26 and 12.48 respectively. These shared-machine checks
cannot establish a speed difference. The FTLS object and textual
interface matched byte for byte. Six bytes differed in the
stock-generated 93,020-byte binary module. Reproducing the two
input modification times on a copy reproduced both binary hashes,
with either a fixed or a random cache path.

For the preceding VisorServices run, sign-in-code on stock showed
chat and then the alert. Mixed showed the identical alert first. In an
earlier control of 48 starts per build, stock opened on that exact chat
twice and on the alert 46 times. Mixed opened on chat three times and
on the alert 45 times. This is a startup ordering difference. The
control does not explain first-read differences on other fixtures.

The new [sign-in check](Tools/VisorSignIn.swift) requires the exact
alert, optionally preceded only by the known underlying chat. It
accepted 20 archived launches and refused nine invalid inputs,
including reversed order, a third screen and a missing alert.

### Linked MessageHit

A stored field can use a nested enum from a separately compiled
record. Keep the defining module in the imported layout, symbol
and reflection metadata. Check file visibility, name shadowing
and the provider's case order before using a saved interface.
The stock comparison exercises 16 client and provider combinations
with 4,096 values each.

At Visor `a382febf` on Linux ARM64, MessageHit stores
`TranscriptEntry.Role` from VisorProtocol between String fields.
MessageCache now has four FTLS sources out of ten. The mixed
VisorHeadless link moved from 162 to 163 implementations (one
synthesized) and four descriptor-only files out of 348. Stock Swift
emitted all nine binary modules and linked the application.

Both MemoryStorage and SQLiteStorage call the FTLS initializer.
All 14 strong definitions matched the stock program. The link had
no separate MessageHit primary or MessageCache archive. The rebuild
matched all 186 application object hashes and both executable hashes.

All 18 first screens matched in the build with temporary interface
caches. The same executables previously had one different first
screen. Chat showed the approval label only on stock at first.
Both builds reached that state. The settled comparisons matched
all 18 fixtures including 12 named phases on both runs.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 317 compiler, ten inventory and 81 differential tests.
The parsers agreed on all 167 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Linked FolderListing

A four-word record can contain one String, one [String] and one
standalone Bool. Compare just the low bit of the Bool on entry.
The Swift sibling test uses both providers and checks default
arguments independently of initializer parameter order. The tests
exercise all three Bool positions, nonzero padding and array ownership.

Following up on MessageHit, a scan of explicit nested type spellings
in these 348 files found no other stored optional or mutable imported
nested enum. TurnWait.work uses a type in its own module. The computed
TurnState.work in VisorClient needs an imported optional StatusItem.Kind.
Four UI files store AgentServerConnection.Project, an imported nested
record. Those uses still need separate support.

At Visor `a382febf` on Linux ARM64, VisorClient now has seven FTLS
sources out of 69. VisorHeadless moved from 163 to 164 implementations
(one synthesized) and four descriptor-only files out of 348.
Stock Swift emitted nine binary modules and linked the executable.

The stock FixtureAgentServer primary calls both the initializer and
the weak hidden default for exists. All 18 strong definitions match
the stock program. The mixed link has no separate FolderListing
primary or VisorClient archive.

The relink with per-action caches reproduced all 185 application
objects and both executables byte for byte. Each interface action
declares one module output in the Bazel action graph. All 18 first
reads and settled screens matched, including both sign-in alerts
and 12 named phases. All 34 parameter rows agree.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
Before the cache-only rebase, SwiftPM passed 318 compiler, ten
inventory and 81 differential tests with all 168 original source files
matching. Both Bazel configurations, persistent worker, both correctness
drivers and both Wasm package checks passed. The rebase changed only
the Bazel interface cache and added the independent sign-in check
to the tested source tree. The linked checks above ran again on
the rebased tree.

### Linked AgentServerError

An Error enum can carry one String case and one [String] case in
either declaration order, with or without empty cases. The Swift
cross-link checks cover the 17-byte value, 24-byte stride, optional
layout, associated values, equality across cases and a round trip
through throw and catch. The interface version for this shape is 140.

One limit from the previous step remains. A stock sibling primary
omitting an empty or nonempty [String] initializer default looks
for a hidden generator that FTLS does not emit. FolderListing
uses a Bool default. Run the [sibling test](Tools/CheckArrayDefaults.swift)
from the root with
`swift Tools/CheckArrayDefaults.swift .build/debug/swiftc`.
Stock linked and ran. The mixed link reproduced exactly the two
missing array symbols for Selection and Batch with Swift 5 and 6,
both unoptimized and optimized, with the runtime linked.

At Visor `a382febf` on Linux ARM64, VisorClient moved from seven to
eight FTLS files out of 69. VisorHeadless moved from 164 to 165
implementations (one synthesized) and four descriptor-only files out
of 348. Stock Swift emitted nine binary modules and linked the app.

All six strong definitions matched stock. AgentServerConnection refers
to the metadata and Equatable conformance. AccountAuthenticator uses
the metadata and Error conformance. The mixed link has no separate
AgentServerError primary or VisorClient archive.

The relink reproduced all 184 application objects and both executables.
The first observations matched on 17 of 18 fixtures, down from 18 on
the same binaries. Only `inspector-container` differed. The mixed
response lacked “Waiting for approval” (hash prefix `193fc042`).
All 18 settled screens and 12 named phases matched. In a separate
control, 24 fresh stock processes followed by 24 fresh mixed processes
each returned the other response (`3d5fc4ee`) on their first read.
The first-read difference remains open. The fixture sends the approval
in a task that the headless `ls` command never awaits, and the transcript
can defer a redraw for one second. The mixed frame already showed Bash,
Deny and Allow. The view captures the activity label by value and reads
the controls in a closure, so an earlier label can survive beside newer
controls, though the frame alone cannot establish the cause.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
All 34 argument rows matched. SwiftPM passed 319 compiler, ten inventory
and 81 differential tests. The parsers agreed on all 169 original
sources. Both Bazel configurations, the persistent worker, both
correctness drivers and both Wasm package checks passed before
rebasing the interface cache and adding standalone checks.
The link, app tests and screens above were verified after the rebase.

### Hidden string array defaults

On Linux ARM64, a stock primary can now omit a `[String]` literal
default defined in another primary compiled by FTLS in the same
module. FTLS emits the weak hidden generator at the argument's
position. Its byte count distinguishes an empty array from an array
containing empty strings. The runtime returns an owned array.
Defaults that name static properties still use their getters.

From the root run
`swift Tools/CheckArrayDefaults.swift .build/debug/swiftc`.
The same two references that previously failed now link and run with
both providers in Swift 5 and 6, with and without optimization.
The checker verifies the references and definitions and mutates
4,096 fresh arrays per combination. The native correctness driver
also calls both generators from a stock sibling primary.

At Visor `a382febf`, only VisorProtocol.o changed among the 184
application objects. Ten array generators in eight records jump to
`ftls1_strings_literal`. All ten names and weak hidden definitions
matched the stock primaries. Both executables contain all ten
symbols. This checks linkage. The sibling driver above exercises
the calls.

Coverage remains 165 implementations (one synthesized) and four
descriptor-only files of 348. Stock Swift emitted the nine binary
modules and linked the app. All 34 argument rows, 18 first reads,
18 settled screens and 12 named phases matched. The earlier inspector
observation remains recorded above.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 319 compiler, ten inventory and 81 differential tests.
The parsers agreed on all 169 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Linked PlacedMessage

A stored property can hold a required imported record whose layout
fits the validated field table. The initializer, getter, copies,
destruction and equality use the defining module. The FTLS interface
records that origin in version 141. The import must be visible in
the declaring file. Missing, ambiguous, shadowed and mismatched
providers fail, as does general access to the imported record's
members through this path.

The native driver compares a 64-byte imported record in an 88-byte
outer value across Swift and FTLS providers. It checks ownership,
offsets, equality, reflection and double optionals over 256 iterations.

At Visor `a382febf` the MessageCache action now includes five of
ten files. FTLS supplies 166 implementations (one synthesized) and
four descriptor-only files out of 348. The stock MessageCache
primary references the descriptor of PlacedMessage. All 12 checked
definitions are present in the FTLS object and in both executables.
The link has no separate PlacedMessage primary or cache archive.
Stock Swift emitted nine binary modules and performed the final link.

Both builds agreed on 34 argument rows, all 18 first screen reads,
all 18 settled screens and the 12 named phases.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 320 compiler, ten inventory and 82 differential tests.
The parsers agreed on all 170 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Validate a resolved Wasm product before binding sources

WasmPackageSession.Selection takes a host's resolved description.
The host gets its answer from its package model. In the Shaker check
that was BrowserFolder and BrowserProgram. FTLS receives a product,
ordered local targets, direct dependencies and Swift paths. It takes
no manifest text and does no file I/O, resolution or evaluation.

Validate the exact dependency closure before asking for file contents.
The same order and paths can hide a different direct import. Compare
the full selections, then bind the original paths once in any delivery
order. Membership is fixed in this session. Source updates recheck the
128 KiB total. The host remains responsible for access to the project
directory and for validating the folder revision and bytes before
activating a candidate.

Shaker `caf66a3d` selected the product `2048`, target `Game2048`
and two original Swift files totaling 16,714 UTF-8 bytes. FTLS accepted
both in reverse order. Compiling them stops at Game2048.swift line 223
column 50. Both Base, Scoring, Run graphs agreed with Shaker, including
the change to Run's direct dependencies. These were graph checks only.

The unchanged Hello World, Counter and edited Counter inputs compiled
to the same bytes as the existing session API. Chromium retained the
count from 2 to 5 to 6 across the increment edit and restore. Native
WasmKit replayed six draws and three actions with fresh and reset
instances. Return values and all 65,536 memory bytes matched each time.

SwiftPM passed 326 compiler, ten inventory and 82 differential
tests. Both parsers agreed on the 170 sources selected in the preceding
Visor build. Both Bazel tests, the persistent worker, both native
correctness drivers and both Wasm package controls passed. No changes
to the Shaker checkout, its default compiler or the guest imports.

### Linked String leftPadded

Linux ARM64 runtime builds can emit a synchronous internal String
extension method with one required Int and a String result. The
receiver follows the ordinary arguments. The hidden definition can
satisfy another primary in its module without adding the method
to the public interface. Implicit count and isEmpty respect local
names. Both labeled calls and overloads are covered.

The native driver checks the hidden definitions and references
across primaries. A stock client exercises both padding directions,
shadowing and six widths including Int.min. Invalid edits followed
by a restore must reproduce the original object.

At Visor `a382febf` the VisorClient action now includes nine of
69 files. FTLS supplies 167 implementations (one synthesized) and
four descriptor-only files out of 348. ConnectionLog has four
calls to String.leftPadded and VisorAgentServer has one. All
five resolve to the FTLS definition in the mixed link. Stock
Swift emitted nine binary modules and performed the final link.

Both builds agreed on 34 argument rows, all 18 first screen reads,
all 18 settled screens and the 12 named phases.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 329 compiler, ten inventory and 83 differential tests.
The parsers agreed on all 171 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Read a local package description in memory

WasmPackageSession.Manifest reads a tools 6.2 manifest and the
complete list of paths under Sources and Tests. The host supplies
both. FTLS does no I/O or execution. A project may define several
products and test targets. Only the chosen product and its direct
and transitive library dependencies enter the selection. The host
can compare it with an independent answer before binding files.

The reader uses a fixed four-level grammar, 64 KiB of text, at
most eight entries per list and 64 paths. It checks every target
including tests. It rejects computed values, conditions, unknown
arguments, external dependencies and resources with source locations.
For example, Shaker's new projects stop on the platforms argument
at Package.swift line 6 column 5. The resolved API remains available.

The SwiftPM comparison used only our own example manifests.
Four package layouts and five products agreed on names, product
kinds and roots, modules, direct edges and source membership. The
ScoreKit program also matched the explicit graph byte for byte
after edits in both optimization modes, and ran against stock Swift.

Shaker's BrowserFolder and BrowserProgram at `caf66a3d` agreed on
Counter, Report and Chain. The latter two were graph checks only.
Counter selected Game and Scores and bound three files in reverse
order. With a dependent edit and restore, Chromium showed 2, 7,
22, 45 and 136. A broken edit retained the last good build. Fresh
and reset native WasmKit runs matched six draws and three actions
including all 65,536 bytes of memory after each call.

SwiftPM passed 334 compiler, ten inventory and 83 differential
tests. The parsers agreed on all 171 files selected in the previous
Visor build. Both Bazel tests, the persistent worker and both native
correctness drivers passed.

### Linked ThreadChange

The Linux ARM64 runtime path can return an internal, immutable
record of five to sixteen words through a failable initializer.
A leading Bool supplies the spare representation. Int and Int
pairs follow it. The emitted getters, tuple labels, metadata and
CustomStringConvertible witness let a stock Swift primary inspect
the result and use its description. The initializer can count
String set matches across an array or a prefix and find the last
member. Membership uses Swift String equality.

A separate stock Swift caller linked the actual VisorClient object
from the application. All 4,608 inputs matched stock Swift at
-Onone and -O, including 76 nil results. For the 4,532 values
the caller checked the description through an existential and
compared reflected fields, including the labeled tuple values.

At Visor `a382febf` the VisorClient action includes ten of 69 files.
FTLS supplies 168 implementations (one synthesized) and four
descriptor-only files out of 348. AgentServerConnection references
the initializer, type metadata and conformance. All 21 required
definitions reach the mixed executable. Stock Swift emitted nine
binary modules and performed the final link.

All 34 argument rows and 17 of 18 first screen reads matched. The
stock inspector alone showed “Waiting for approval” on first read.
All 18 settled screens and the 12 named phases agreed.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 339 compiler, ten inventory and 84 differential tests.
The parsers agreed on all 172 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Select and compile a local package in a Worker

The browser can ask the FTLS Wasm reactor to describe a local
Swift product before sending any source text besides Package.swift.
The second call checks the supplied graph against a new description
and accepts exactly the selected files. Each request is a fresh
session. The selection records direct edges even where two different
graphs have the same order. A library exposes root functions. A
supported SwiftUI executable produces a snapshot guest.

Startup loaded compiler.js, worker.js and the local ftls.wasm.
The JS host provides messages, clocks, random bytes, console output
and empty arguments and environment to the reactor. It denies files
and gives the reactor no network, storage or page imports. A browser
Worker can use fetch itself. The trusted host only fetches the
compiler at startup. Manifest reading, compilation and linking use
the supplied bytes. No project code runs in the Worker.

Chromium compiled Counter from Shaker's Scoreboard selection
(three of five files in two targets). Both original and edited
guests matched native FTLS byte for byte. The state moved from 2
to 7 and 22, then to 45 after a dependency edit and 136 after
restoring it. A broken edit left the working guest in place.
WasmKit matched six draws and three actions including each
64 KiB memory image in fresh and reset runs.

The host alone decides when to activate a candidate. A separate
Chromium check disabled networking after initialization. With
the README revision check, an overdue file grant, an overtaken
successful compile, malformed source and a closed compiler all
left the latest good module runnable.

The three files loaded in the check (compiler.js, worker.js and
ftls.wasm) grew from 11,488,375 bytes to 11,503,610, up 15,235.
With each file compressed separately by gzip -9n the total grew
from 3,448,833 to 3,456,712 bytes, up 7,879. The reactor itself
is 11,481,707 bytes, up 10,895. Both stages used the same Swift
6.4.2 WASI SDK and Check.swift --stage at -Osize. These are
opt-in compiler assets. Shaker's page and default stay unchanged.

SwiftPM passed 339 compiler, ten inventory and 84 differential
tests. Both parsers agreed on 172 selected Visor sources. Both
Bazel tests, the persistent worker, both package checks and the
staged Chromium suite passed. The native compiler and test source
hashes outside Tools/BrowserWorker matched the parent, where both
native correctness drivers passed.

### Linked OutlineMetrics

The Linux ARM64 backend can emit an internal caseless enum
whose only members are internal static Double or CGFloat constants.
It accepts bounded nonnegative decimal literals. It checks the
type name against local and imported declarations and requires a
Foundation or SwiftUI import for CGFloat. Storage, addressors,
getters and type metadata retain the declared Swift types.

The native driver compares aligned, stable storage addresses and
getter results. A stock Swift client also reads integer and fractional
values and reflects the declaring types. Both providers passed at
-Onone and -O.

At Visor `a382febf`, FTLS supplies three of 103 VisorUI files.
That makes 169 implementations (one synthesized) and four
descriptor-only files out of 348. ArchivedRow and VisorRootView
each call the glyph addressor twice and the gap addressor once.
All eleven required definitions reach the mixed executable. In
both final binaries the constants in read-only storage have the
same binary64 bits for 16 and 8. Stock Swift emitted nine binary
modules and performed the final link.

All 34 argument rows, all 18 first reads, all 18 settled screens
and the 12 named phases matched.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 341 compiler, ten inventory and 85 differential tests.
The parsers agreed on all 173 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Read minimum Apple platform versions

WasmPackageSession.Manifest keeps native deployment minimums
in declaration order. This lets the Wasm compiler read the
Package.swift used for an Apple build. It does not choose an SDK
or change availability checking. The Swift selection covers the
graph. A Swift host checks the minimums separately. The browser
reports them with the selection and verifies them again before
compiling. Omitted, reordered and changed minimums fail that check.

Twenty lists matched SwiftPM's package descriptions. They cover
every accepted integer version alone and a pair in both orders.
Duplicates, empty lists, computed values and unsupported versions
are refused at the manifest.

We checked nine products in Shaker's seven unmodified template
inventories in the browser. The SwiftUI
App now produces a 376-byte guest in Chromium and native FTLS.
The bytes match the independently resolved product. FTLS checks
fixed preview syntax. Swift 6.4.2 using the Isomer modules and
plugins from Visor `a382febf` refused the same App.swift at line
17, column 2 because it could not resolve the Preview macro.
The Command
Line Tool agrees on the executable graph only. The browser used
the snapshot selection for this description without compiling the
CLI. Command output is a separate step. The library and combined
project still use unsupported custom paths at lines 12 and 16.
Design Workshop needs a package dependency and both Creative Album
variants require multi-target products, all at line 8.

### Restarting the browser compiler

A page can cancel a compile by closing its Worker and starting a
new one. We checked the preceding Worker build (`d73f0920`)
in Chromium 157 on Linux ARM64. It loaded the page and compiler.js
once in a fresh profile. Each trial created a compiler, checked
Shaker's two-target Counter selection, compiled three files,
instantiated the result and drew the first snapshot. All eleven
guests matched the 852-byte native FTLS result.

| Elapsed milliseconds | First uncached | Ten cached, median | Ten cached, worst |
| --- | ---: | ---: | ---: |
| Constructor to ready message | 61.1 | 54.75 | 62.2 |
| Ready to first snapshot | 62.4 | 50.6 | 57.1 |
| Constructor to first snapshot | 123.5 | 105.9 | 116.7 |

The server used localhost, gzip and the Worker policy in the
[embedding notes](Tools/BrowserWorker/README.md#embedding-and-cancellation).
Only the first trial requested worker.js and ftls.wasm. Chromium
had four CPUs in a shared 16-CPU container during a Visor test
run. The load averages were 9.73, 9.10 and 9.40. This excludes a
remote download and display time. Choose a deadline on the host
device.

SwiftPM passed 344 compiler, ten inventory and 85 differential
tests. The parsers agreed on 173 selected Visor sources. Both
Bazel tests, the persistent worker, both correctness drivers,
both Wasm package checks and the Chromium suite passed. WasmKit
matched Counter in both fresh and reset runs.

### Linked TrailingPane

On Linux ARM64, FTLS can emit an internal Hashable enum with
one empty case and one case carrying a Hashable record of two
Strings. It emits metadata, value witnesses, equality and hashing.
The record still comes from stock Swift in the app.

The native driver compares both case orders with stock Swift
at -Onone and -O. It checks 32-byte layout including optionals,
copies, erased values, reflection, equality and the hash input
order using a separately compiled Swift client.

At Visor `a382febf`, FTLS supplies four of 103 VisorUI files.
That makes 170 implementations (one synthesized) and four
descriptor-only files out of 348. All nine required TrailingPane
definitions reach the mixed executable. EnvironmentValues+TrailingPane
references the type descriptor. AgentScreen, VisorRootView and
DefaultOnboardingView reference it, the metadata and the Equatable
conformance descriptor. This establishes linkage. The native driver
separately exercises the hash method.
Stock Swift emitted nine binary modules and performed the final link.

All 34 argument rows, all 18 first reads, all 18 settled screens
and the 12 named phases matched.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 346 compiler, ten inventory and 86 differential tests.
The parsers agreed on all 174 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Link a package command with stdout

Select `.command` in Swift or `"command"` in the browser.
FTLS links a scalar main.swift with its package libraries and
exports memory and _start. The linker reads the root syntax before
assigning call indices and reuses it for type checking. A silent
command needs no imports. A printing command imports only fd_write.

For static text and the line ending the 65,504-byte maximum is
inclusive. Reserve twelve bytes per signed 32-bit integer including
the line ending. The first extra byte produced a diagnostic and
left the previous build intact. The stock command and guest agreed
on all bytes at the limit. Empty, comment-only and declaration-only
programs compiled. An invalid unused body was refused.

Shaker's two-target Report produced the same 500-byte guest in
native FTLS and Chromium. The unmodified program printed -14 and 7.
An edit to the library changed these to -9 and 5. A broken edit
produced a diagnostic and restoring the source recovered identical
bytes. Chromium, Node and WasmKit ran the commands. The hosts tested
short writes, and the correctness driver also checked errors,
over-reporting, zero progress, re-entry and exhausted fuel.

The original Command Line Tool still stops at readLine on line 2.
No stdin, arguments, environment or filesystem are available.

SwiftPM passed 351 compiler, ten inventory and 86 differential
tests. The parsers agreed on 174 selected Visor sources. Both
Bazel tests, the persistent worker, both correctness drivers,
both Wasm package checks and the Chromium suite passed.

### Linked SubSessionRoute

Both parsers retain the second associated value label. On Linux
ARM64, FTLS can emit an internal Hashable enum with 2 to 32 cases
carrying one or two Strings each. At least one case needs a pair.
The runtime uses the case tag to determine which fields to copy,
destroy, compare and hash. The metadata preserves the tuple labels.

The stock Swift client checks the 33-byte layout, 40-byte stride,
nested optionals, a following sentinel byte, value copies,
reflection, equality and hashing. A label-only edit matched a fresh
compile. Unsupported payloads and Swift bodies using the new type
remain outside this subset.

At Visor `a382febf`, FTLS supplies five of 103 VisorUI files.
That makes 171 implementations (one synthesized) and four
descriptor-only files out of 348. All nine required SubSessionRoute
definitions reach the mixed executable. VisorRootView contains
29 relocations to the type descriptor, metadata and the Hashable
and Equatable conformance descriptors. None is a direct call.
Stock Swift emitted nine binary modules and performed the final link.

All 34 argument rows matched. On first read 17 of 18 screens
agreed. Only the mixed Inspector showed “Waiting for approval”
(`3d5fc4ee` versus stock `193fc042`). The label was the only
JSON difference. In the separate settling check both builds showed
the label on reads one and two, then the same About sheet on
reads three and four (`32741229`). All 18 settled screens and
all 12 named phases matched.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 353 compiler, ten inventory and 87 differential tests.
The parsers agreed on all 175 selected files. Both Bazel tests,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Read bounded command input

Package commands can use `if let name = readLine() { … }` with
an optional else. The command checks the remaining input budget
before each read, probes one extra byte only when needed, and
charges fuel for scanning and UTF-8 decoding. It checks an entire
print against the remaining output budget before the first write.
A host can report limit errors using the optional commandStatusOffset
in the Swift build and Worker reply. No new guest exports.

Six silent and print-only controls retained identical bytes.
Output matched stock Swift for raw quotes and backslashes, multiline
indentation, escaped line endings, blank lines and exactly 65,504
normalized bytes. The native parser already decodes these forms.
Interpolation and malformed literals were refused.

Shaker's unchanged Command Line Tool (1,090 bytes) and three-target
Chain (1,526 bytes) produced the same guests in Chromium and native
FTLS. WasmKit and Chromium matched stock Swift on 13 byte streams
per command, including split UTF-8, malformed input, NUL, CRLF and
a final bare CR. Each command linked again without input and
recovered its original image after a broken edit.

SwiftPM passed 356 compiler, ten inventory and 87 differential
tests. The parsers agreed on 175 selected Visor sources. Both
Bazel tests, the persistent worker, both correctness drivers,
both Wasm package checks and the Chromium suite passed.

### Forward isolated static text properties

On Linux ARM64, a public enum can forward a public static
`@MainActor` property of type `String?` to another such property.
The getter reads it and the setter assigns newValue directly.
FTLS emits the getter, setter, modify coroutine and metadata.
The interface preserves isolation for subsequent callers.

Resolve the owner from an imported FTLS interface or configured
stock Swift actions. The latter path checks sources and producer
artifacts and follows at most one single-file re-export. It reads
the supported declaration from the original sources. Stock Swift
remains responsible for compiling that provider. A missing edge,
second owner, unsupported accessor or mismatched action fails
before code generation.

A separate client used Visor's original Pasteboard.swift from
a382febf and Isomer's stock Clipboard through a recording host.
Fast and Compatible each matched all seven public symbols with
and without optimization. Swift 5 and 6 clients at -Onone and -O
matched stock in all 24 links, with and without an extra actor
client. Each link ran 96 rounds including nil, embedded NUL,
long text, throwing inout calls and a direct modify callback.
All 26 invalid graph controls were refused.

This exercises the library API. VisorHeadless still uses stock
VisorPasteboard until the Bazel actions supply those same inputs.
The linked count stays at 175 of 348.

SwiftPM passed 357 compiler, ten inventory and 88 differential
tests. Both parsers agreed on all 175 selected Visor sources.
Both Bazel tests, the persistent worker, both correctness drivers
and the two Wasm package checks passed.

### Choose the window from the App entry

In a SwiftUI package, @main chooses the window. A trailing #Preview
can show a different local view with no required arguments, or
occupy its own Swift file. FTLS validates the call and checks that
view without adding records, state slots or actions to the window.
It never executes a macro. Refuse unsupported traits, bodies,
companions or additional scenes at the original file and line.

An inactive companion file can test literal os and canImport
conditions. The README lists the exact Wasm answers and the
additional conditions accepted in files that still have live code.

Shaker’s Dawn and Dusk controls each produced 388 bytes. The
Guide fixture with a separate App, screen and preview produced
644 bytes. Native FTLS and the compiler in Chromium agreed on
every guest byte and the initial draw. Reordering files, changing
only a preview or removing it left the window unchanged. A bad
edit gave its original path and line. Restoring it recovered the
same bytes. WasmKit replayed fresh and reset instances.

SwiftPM passed 361 compiler, ten inventory and 88 differential
tests. Both parsers agreed on 175 Visor sources. Both Bazel tests,
the persistent worker, both correctness drivers, both Wasm package
checks and the Chromium suite passed.

### Linked VisorPasteboard

A Bazel aspect reads the configured rules_swift compile actions for
the imported module and its single re-exported dependency. It supplies
the declared Swift sources, module outputs and a description of the
edges, target, build configuration and Swift modes to the FTLS action.
The worker checks those inputs. A test library forwards optional text
through a separate facade and exercises normal and throwing inout writes.

At Visor `a382febf`, unchanged VisorPasteboard joins VisorProtocol
and VisorServices as a complete module of FTLS implementations. That
makes 172 implementations (one synthesized) and four descriptor-only
files out of 348. All seven pasteboard definitions reach the mixed
executable. Nine stock Swift files make direct calls, two to the getter
and seven to the setter. The FTLS object and both interface artifacts
match the separate compatible-mode build byte for byte. Compared
with the preceding 175-file build, 177 of 178 application objects
are byte-identical. Only the pasteboard object changed.

The link took six FTLS and 172 stock application objects. Stock Swift
still built Isomer and IsomerPortable, emitted all nine Visor binary
modules, three from FTLS interfaces, and performed the final link.
The headless run checks the linked code and leaves the system clipboard
untested. All 34 argument rows, 18 first reads, 18 settled screens and
12 named phases agreed.

Both builds ran 83 tests, passed 83, skipped 12 and failed none.
SwiftPM passed 361 compiler, eleven inventory and 88 differential tests.
The parsers agreed on all 176 selected files. Both Bazel suites,
the persistent worker, both correctness drivers and both Wasm
package checks passed.

### Reuse local Wasm libraries across selections

A host can keep a successful build's dependency cache and offer it
to a fresh package selection. Reuse checks the package, toolchain
digests, flags, direct edges, source bytes, imported signatures and
link slots. A miss also invalidates the importing libraries. Only
library objects can be reused. The root still compiles. The host
retains the last successful result through errors or cancellation.

Three edit sequences exercised Counter, Report and Chain. All 19
successful builds matched a fresh image and command status offset.
The three failed edits matched fresh diagnostics. On an edit confined
to Chain's entry point, Base and Scoring each parsed zero files and
reused one function. Changing Base rebuilt both. Removing a WASI
import also rebuilt both. Node and WasmKit agreed on the command
outputs and on the Counter draws and taps.

The cache is opt-in through the Swift library. The browser Worker
still treats each request independently. No files, cache objects or
compiler processes are shared between hosts.

SwiftPM passed 366 compiler, eleven inventory and 88 differential
tests. Both parsers agreed on 176 Visor sources. Both Bazel suites,
the persistent worker, both correctness drivers, both Wasm package
checks and the Chromium suite passed.

### Local target paths

The literal manifest reader now assigns files using target paths,
exclusions and explicit sources. A project can place a target at
the root or nest others inside it. The host supplies the full list
of Swift paths. Unknown entries and overlapping owners stop the
selection before it can request any source text. The Worker checks
the unassigned file list on compile as well as the selected graph.

In 38 SwiftPM comparisons on Linux, FTLS found identical owners in
22 cases and refused the same six invalid selections. It also
refused ten selections SwiftPM allowed, including missing exclusions,
overlapping entries in one source list and unsupported paths.
With both changes, the Chromium inventory checked all nine Shaker products. MyApp and
MyCLI built. The remaining seven stopped at unsupported declarations
or manifest arguments. The fresh and reset WasmKit runs reproduced
the browser's results and full memory for the Counter edit.

All 40 focused package tests passed in isolation on the dependency
reuse base. The next entry records the combined checks.

### Linked TranscriptEntry predicate

An internal Boolean getter can switch on a nested enum in an
imported record. The ARM64 implementation borrows the receiver,
reads fields at checked offsets from the defining module and
short-circuits Boolean expressions. It accepts exhaustive, distinct
cases and checks String and supported Array emptiness. Other cases
receive diagnostics. No copy of the provider's metadata is emitted.

The unchanged `TranscriptEntry+ToolCall.swift` moved VisorClient from
10 to 11 of 69 sources. The headless build links 173 implementations
(one synthesized) plus four descriptor-only files out of 348. The
stock caller in `AgentServerConnection+Earlier.swift` retains one
direct call and one key-path relocation to the hidden getter. The
mixed link omits stock's unused property descriptor. A separate
Swift 5 and 6 check at both optimization levels exercised direct and
key-path reads, array predicates and mutation on a copy. All 16
combinations agreed on 405 inputs.

The executable linked six FTLS and 171 stock application objects.
Stock Swift emitted all nine binary modules, three from FTLS
interfaces, and linked the executable. Only the VisorClient object
changed among the 177 retained paths. All 34 argument rows matched.
The first reads matched on 17 of 18 screens. For sign-in the stock
build opened on the alert. The mixed build showed chat first, then
the same alert on read two. All 18 settled screens and 12 named
phases matched.

Both builds ran 83 tests, passed 83, skipped the same 12 and failed none.
The linked run used the predicate change on the dependency reuse base,
before the independent manifest change. Its 368 compiler, eleven inventory
and 89 differential tests passed. Together the changes passed 372 compiler,
eleven inventory and 89 differential tests, both correctness drivers,
both Bazel suites, the persistent worker, both Wasm package checks
and Chromium. Both parsers agreed on 177 original Visor files.

### Multiple library roots

A local library product can name several targets. The in-memory
compiler checks all roots and their combined dependencies, builds
each target once and links one import-free Wasm module. It keeps
root order in the selection even when build order stays the same.
Two roots cannot export the same function name. The Worker still
requires one root and reports a diagnostic for a larger selection.

SwiftPM and stock Swift checked six package shapes. Five linked with
FTLS in Explicit and Fast modes. Their ten Wasm modules agreed with
stock calls at five inputs in both Node and WasmKit. The sixth
uses a name collision that stock can qualify by module. FTLS refused
it at the Wasm export boundary.

The focused library tests exercise shared dependencies, overlapping
roots, name collisions, missing targets and invalidation.

### Ordered library roots in the Worker

The Worker checks a library's ordered roots, dependencies and target
membership against its manifest before calling a deferred file loader.
A single root can still be implicit. The loader receives only the selected
paths. The host remains responsible for the source revision.

In Chromium, MyApp and MyCLI compiled from the nine Shaker product
selections. Both CreativeAlbum manifests now stop at package
dependencies. The remaining five selections also give diagnostics.

Together the library and Worker changes passed 376 compiler, eleven
inventory and 89 differential tests. Both Bazel suites, the persistent
worker, both correctness drivers, both Wasm package checks and the
Chromium suite passed. WasmKit checked both screen revisions in
fresh and reused instances.

### Select copied resource names

Literal .copy rules select project files by target and destination.
The host supplies an inventory of verified names, including excluded
Editor.swift when present. Checking the inventory requires no resource
contents. This first step refuses to compile a selection that needs
bytes until the host can supply them.

SwiftPM and FTLS agreed on ten bundle destinations in two accepted
packages. FTLS refused eighteen other cases, including some SwiftPM
accepts on Linux, such as names differing only in case. Both Notebook
executables and the library select ProjectLibrary/Message.txt.

The isolated package suite passed 48 tests. This step handles literal
copies only. It does not process or localize resources.

### Bind resources to compiled products

The native selection and Worker now accept the selected files' exact
bytes. Resource contents participate in dependency reuse. A successful
build returns the image and its resources together. Changed selections
are rejected before the deferred loader runs.

In Chromium, four Notebook products reached source compilation
with a checked copy of ProjectLibrary/Message.txt. The combined app
and both library selections stopped at Greeting.swift line 3. The
combined command stopped at main.swift line 4 on the imported String
property. Standalone MyApp and MyCLI still matched the reference
guest bytes. No host filesystem is exposed to a guest.

The two changes passed 382 compiler, eleven inventory and 89
differential tests, Bazel tests, the persistent worker, both correctness
drivers and both package checks. Chromium checked edited resources,
rejected mismatches and recovery. WasmKit checked both screen revisions.

### Check copied files across hosts

The Swatches fixture builds a library and a command from one manifest.
The Worker and native checks load only selected files. Editing a command
caption reuses the library. Editing the library's own copy invalidates it.
The scalar program does not read the copies, so its code stays identical.

SwiftPM preserved both Ink.txt files under their different subfolders
and placed Caption.txt in the command bundle. Report printed Swatches,
29 and 1. Node and WasmKit agreed with the stock output.

The browser check edits and restores the copies while inspecting each
returned resource alongside its corresponding Wasm image.

### Check computed bundle text

The package checker resolves two Foundation calls in public static
computed String properties. It checks the imported declarations,
receivers, labels, argument types and throwing convention, then
evaluates the typed bindings against an immutable resource snapshot.
All branches are checked, including ones after an earlier miss.
This checker is internal and does not yet enable executable reads.

The unchanged Shaker getter agreed with Linux SwiftPM in twelve
cases including invalid UTF-8, a missing file, an edit and restoration.
Two more inputs with byte order marks were refused pending Apple
evidence. Four forms with local bindings, if let and a helper agreed
on valid, invalid, missing and restored content.

The focused suite passed 55 tests. SwiftPM passed 387 compiler,
eleven inventory and 89 differential tests. Both Bazel suites,
the persistent worker, both correctness drivers and the Wasm
package checks passed. The SwiftPM and Bazel package transcripts
were identical. Chromium passed the Worker checks. WasmKit agreed
on the snapshot bytes in fresh and reset instances. Command imports,
preview use and a standalone library export remain to be implemented.

### Import immutable text into a command

A package command can print a public static String from a directly
imported library with copied resources. A library with no dependencies
can provide checked immutable text. It contributes data to the image
without allocating a function slot. The resource bytes take part in
reuse checks. Edits to the source and the bundle activate together.

Missing imports, shadowed names and oversized images are refused.
A failed edit leaves the earlier image and its copies active. The
snapshot consumer and a standalone String export remain separate work.

In a private test the original Notebook package from Shaker's Toolkit
template built MyCLI with its ProjectLibrary dependency. Six versions
of Message.txt included invalid UTF-8, Unicode, an embedded zero,
empty content and a restoration. Each ran with a name and with EOF
in both explicit and fast modes. The private browser trial used the
unchanged manifest, source and resource grants captured by Shaker's
Swift folder code. It ran the terminal prompt in Chromium, changed only
the message from Hello to Ciao and checked both responses. The host
simulated the final revision check outside the editor.

All 24 outputs agreed with Linux SwiftPM in Chromium, Node and WasmKit.
The browser Worker produced twelve byte-identical command images
compared with native FTLS. The isolated Shaker host retained a pending
input prompt through an invalid source edit, cancellation and stale
activation. The combined app and standalone library still stop at
Greeting.swift line 3 with an enum diagnostic.

In a separate package, two directly imported libraries each supplied
Files/Tag.txt and a third exported an integer function. Chromium, Node
and WasmKit matched SwiftPM on 20 outputs each. SwiftPM and the Worker
both refused a missing import and an ambiguous name. Editing one copy
reused the other two libraries. An unchanged rebuild reused all three.
Fresh, incremental and browser images matched byte for byte. Renaming
a namespace before fixing the caller preserved the previous image
until both sides agreed.

SwiftPM passed 393 compiler, eleven inventory and 89 differential
tests. Both Bazel suites, the persistent worker, both correctness
drivers and the Wasm package checks passed. Chromium and WasmKit
also passed the independent snapshot checks.

### Separate the inventory from copied files

Supply up to 1,024 non-Swift names from a folder snapshot. The
manifest and Worker return unclaimedPaths separately. A name alone
does not grant access to its bytes. Only selected copies are passed to
the resource reader. An excessive inventory reports the total and a
top-level group with the most entries.

The limit of 128 files applies to claimed paths across the package.
The 2 MiB content budget still applies to the selected product.
Unclaimed names retain their spelling. A hidden file under a copied
folder is refused by name.

An isolated Chromium folder import used the original Shaker Toolkit
directory and matched the packet made by Shaker's Swift host. The
opt-in picker read Package.swift, two Swift files and the copied text.
It skipped unclaimed files, the editor, tests and the other executable.
Changing only the text changed the terminal output. Hidden and missing
copies, a copy outside the test host's Resources grant and oversized
contents all stopped after the manifest. Cancellation stopped further
reads and the next import succeeded. This was a private adapter trial.
Shaker's existing Swift-only picker still filters out non-Swift files.

SwiftPM passed 394 compiler, eleven inventory and 89 differential
tests. Both Bazel suites, the persistent worker, both correctness
drivers and the Wasm package checks passed. Chromium checked the full
inventory, refusal at 1,025 names, byte-distinct unclaimed spellings
and stale selections. The 24 command comparisons and the WasmKit
snapshot checks passed.

### Locate unsupported bundle getters

A command resolves a library's text namespace only in a file that
imports that library. A dependency edge or an import in a sibling
file gives no such access. The bundle parser accepts comments and a
plain Swift import before Foundation. An unknown preceding import
is diagnosed at its name.

When the checker cannot handle a parsed getter body it names the
namespace and property, preserves the expression's file, line and
column, and explains which rule failed. The wording distinguishes a
current FTLS limitation from a language rule. Errors while reading
the resource still report the file involved.

Stock SwiftPM ran two variants of the same getter with a present
and a missing file. One lowercases its fallback and one uppercases the
result. FTLS refused both, pointing to Chapter.heading on the line
of the unsupported expression.

A local enum with an Int getter or stored property of the same name
printed 7 in SwiftPM and FTLS, including when a sibling file imported
the library. An importing command without a local declaration printed
the library's A. Explicitly importing the library and declaring the
same namespace locally in the command is still unsupported. SwiftPM
selects the local declaration in that case. FTLS reports the conflict.

SwiftPM passed 397 compiler, eleven inventory and 89 differential
tests. Both Bazel suites, the persistent worker, the two correctness
drivers and the Wasm package checks passed. WasmKit agreed on fresh
and reset snapshots. Chromium reported First.value and the affected
line for both String calls in both modes. The active command still
ran after each refusal. A corrected rebuild reproduced the earlier
image byte for byte. The combined changes also passed the 24 Notebook
comparisons and 20 Chromium comparisons against SwiftPM for two
libraries. The offline terminal reopened and recovered from edits.

### Preserve identifier spelling

Swift compares identifier spellings by bytes. Swift String equality
can equate two spellings that name different declarations. Both FTLS
parsers now reject non-NFC identifiers before binding them, including
inside backticks. The diagnostic shows the original and NFC code points
at the token. Long names show an excerpt around the first difference.
No source text is normalized. Comments and string values keep their
bytes. ASCII identifiers bypass normalization. The check uses the
Swift standard library's underscored `_nfcCodeUnits` API on both hosts.

Stock accepts distinct composed and decomposed declarations in the
same scope. FTLS temporarily refuses the latter, even as an otherwise
valid standalone Wasm export. The old decomposed export edit remains
in the reuse test. Both fresh and warm compiles must refuse it, then
produce the original bytes when the spelling is restored. A separate
edit between two NFC names must still change the exported bytes.

Seven probes exposed incorrect bindings in local, type, method,
getter and function lookup, including K and U+212A. Swift 6.4
refused all seven and FTLS now does too. Checked host inputs include
product selection, dependency edges, target edits, interface members
and Wasm entry names. Module and target names use the existing ASCII
identifier subset. Product and export requests compare exact bytes.

The standard libraries in Linux Swift 6.4 and WASI Swift 6.4.2
agreed on all 20,034 rows of the [Unicode 17.0 normalization
tests](https://www.unicode.org/Public/17.0.0/ucd/NormalizationTest.txt)
for NFC. The check also compared Swift String equality against the
expected NFC bytes for every pair of columns. All 1,094,978 scalars
outside part 1 retained their spelling when normalized in isolation.
These checks cover the standard library operations used here. They
do not establish Unicode compatibility on other toolchains.

SwiftPM passed 402 compiler, eleven inventory and 90 differential
tests. Both Bazel suites, the persistent worker, both correctness
drivers and the Wasm package checks passed. The Chromium Worker
reported U+212A and the spelling K, then compiled and ran the corrected
function. WasmKit agreed on fresh and reset snapshots.
For the same staging procedure the browser compiler grew from
11,905,665 to 11,915,110 bytes, or 3,580,618 to 3,584,953 with
gzip level 9. This adds no separately shipped Unicode database.

### Display imported bundle text in snapshots

An executable snapshot can import a library's checked String property
directly in `Text` or `Text(verbatim:)`. A computed String displays
verbatim. Its Markdown punctuation and Unicode spelling survive the
round trip. No new snapshot operation or host filesystem is needed.
The screen file must import the direct dependency. A sibling App's
import cannot supply it. Ambiguous and shadowed names are refused.

Only the same resource-backed leaf libraries as in commands qualify.
A label still fits at most 32,768 bytes and the complete snapshot must
fit 49,152 bytes. A changed getter or resource invalidates the affected
binding. Failed compilation preserves the last successful build.

Shaker's generated Notebook package supplies the original SwiftUI
screen, App, preview and ProjectLibrary. The Worker and native FTLS
compiled the same MyApp selection in Explicit and Fast modes. Hello
produced a 364-byte guest. Six resource revisions per mode covered
Hello, Unicode, embedded NUL, invalid UTF-8, empty content and
restoration. Invalid UTF-8 displayed the Swift getter's own fallback.
Chromium matched all twelve native images and snapshot payloads.
WasmKit checked two draws per image in fresh and reset instances.
Stock SwiftPM exercised the common getter through the command target.
The [browser check](Tools/BrowserWorker/README.md#notebook-comparison)
now includes the unchanged template, a native FTLS comparison and
three invalid edits. The page needed only the test document, two
scripts and the FTLS reactor. No Apple SwiftUI or installed Shaker
application run was made here.

A separate three-target trial combined label and increment libraries.
Changing only the resource reused the rules library. Changing the
increment reused the resource library. The host carried the page
count through eight taps from 0 to 2, 4, 10 and 12 with stable node
IDs. Chromium matched all four native images. Three rejected edits
left the last guest active. Restoring both inputs produced the
original bytes. WasmKit replayed the action and draw traces.

In an isolated Chromium host the four executable products from
Shaker's seven templates ran offline. The host fetched one FTLS
reactor and no LLVM assets. A fresh tab reopened Toolkit MyApp and
displayed Hello. The five standalone library products and all eleven
Examples products remain outside the verified set for this compiler.
The Examples manifest exceeds the eight-product limit. SwiftPM
reported eight dependency-free executable targets. Supplying those
graphs directly exposed language or import errors in all eight. The
other three still need SDK products.

SwiftPM passed 406 compiler, eleven inventory and 90 differential
tests. Both Bazel suites, the persistent worker, both correctness
drivers and the Wasm package checks passed. The template check
retained the previous screen after invalid syntax, a missing property
and an unsupported String call. The browser compiler grew by 10,104
bytes, or 3,194 bytes with gzip level 9. Staging still copies the
same four files. The default compiler is unchanged.

### Select a small graph from a larger manifest

A package can declare 32 products and 32 targets. Each target's
dependency closure and the union of a product's roots and dependencies
must still fit eight modules. Shared dependencies count once. Check
all declared graphs before granting access to any file. The Worker
and the native API keep the same file and byte budgets.

The unchanged Shaker Examples manifest lists eleven products and
fourteen targets. It now reaches the unsupported dependencies argument
at line 20. No additional application runs. The browser still runs
four of nine template products at the Notebook pin and none of the
eleven examples. Shaker's integrated 0.76 draft adds Slide Deck,
Document and Spreadsheet. Stock SwiftPM lists twelve products in ten
manifests. Four run in Chromium. The three new libraries stop at
their package dependencies.

In a separate 32-library package with 64 files, stock SwiftPM built
the last target. Native FTLS compiled every product separately.
For the last product, Chromium read only the sixteen files in its
eight modules. The native and Worker images matched byte for byte
at 963 bytes with one million fuel units per call. Inputs −1000, 0
and 232 gave −992, 8 and 240, matching the stock client. A 33rd
product failed before any read. Restoring the manifest restored the
same image. Tests also reject a 33rd target, a ninth transitive
module and a ninth distinct module across multiple library roots.

SwiftPM passed 408 compiler, eleven inventory and 90 differential
tests. Both correctness drivers, both Bazel suites, the persistent
worker and both Wasm package checks passed. Chromium matched all
twelve native Notebook images and retained the previous screen
through three invalid edits. WasmKit agreed on fresh and reset runs.

### Allow a test target to depend on an executable

The literal manifest reader allows a test to name an executable
directly, including alongside a library. This is the shape of
SlalomGameTests and SceneTests in Shaker's Examples. Test targets
remain outside every product grant. Requesting one directly reports
that FTLS cannot run tests yet. A real product with the same name
remains selectable.

Stock SwiftPM 6.4 and FTLS accepted the three positive manifests
with an executable, a library or both as test dependencies. The
stock tests imported those modules and ran one test in each package.
The corresponding stock executables printed 4. Native FTLS linked
the same 394-byte command for all three. Running that image in a
WASI host printed 4. The earlier Worker accepted just the library-only
case.

A second stock package had one test importing three executables and
a shared library. Its test ran and passed. Native FTLS selected each
executable separately, granting only that executable and the shared
source. All three 480-byte Wasm images matched their corresponding
stock command output (3, 5 and 7).

Both readers refused a missing edge, a cycle across targets, two
self-cycles and an executable depending on a test. Two intentional
differences remain. Stock warned and ran the duplicate dependency
case and allowed a library to depend on an executable. FTLS refused
both. Separate regressions compared the complete command and snapshot
images with and without the test target. Both comparisons were
byte-identical.

Chromium matched the native images in both exercises. It refused
attempts to reuse another executable's selection before requesting
any sources. Switching back restored the first image. No test
file was requested.

SwiftPM passed 410 compiler, eleven inventory and 90 differential
tests. Both correctness drivers, both Bazel suites, the persistent
worker, browser and WasmKit checks passed. The unchanged Shaker
draft still runs four of twelve template products and none of
eleven examples. The Examples manifest still requires package
dependencies resolved by the host.

### Check SDK geometry in package snapshots

A package snapshot can import CoreGraphics or reach its CGFloat and
CGSize through Foundation. The compiler computes supported geometry
with built-in lowering. No SDK library is linked. The package condition
parser checks module presence separately from API support. The reusable
library key and Worker graph key include the tag and SHA-256 of the
single-threaded WASI SDK from Isomer 0.87.1. The optional host test follows
Shaker's Isomer pin and checks the release's SDK against the key.
It accepted Isomer 0.87.1 with isomer-6.4.2.12
and refused a 0.80.1 control with isomer-6.4.2.11. The pinned digest is
`889b89e160f46481feb08c51e62d373bd8610fded4ea6798c514edfb9f64cb3b`.

Stock Swift built the unchanged CoreGraphics CGFloat and Geometry
sources from isomer-6.4.2.12 on Linux and wasm32. CGSize is 16 bytes,
with two binary64 fields at offsets 0 and 8. A client against the pinned
WASI SDK chose Double for a floating literal and for mixed arithmetic,
and CGFloat for a CGFloat plus a floating literal. An integer literal
was ambiguous between the two overloads. Swift accepted conversions
of scalar values both ways and rejected arrays and inout arguments
both ways. General overload resolution and implicit conversions remain
outside the snapshot subset.

The stock WASI SDK exposed Swift, CoreGraphics, Foundation,
FoundationEssentials, FoundationInternationalization,
IsomerFoundationInternationalization, Observation, FoundationNetworking,
WASILibc and IsomerDispatchTime. It lacked MapKit, UIKit, Isomer,
IsomerMapKit and PlatformServices. SwiftUI is absent from the bare
SDK and supplied by the snapshot host. Native FTLS, Worker product
selection and the coverage script's resolved graph agreed on all
sixteen conditions in both directions, including SwiftUI in snapshots.

Stock SwiftPM and a stock WASI client can use a local target called
CoreGraphics. Both printed 17 in a separate shadowing test. FTLS
keeps SDK identities unambiguous and names the reserved module when
refusing this case before granting source access.

At Shaker ddacb46d three examples moved past the Foundation import.
FTLS still expects a SwiftUI import in DatePlanner's model file and
refuses FoundationNetworking in HackerNews and MapKit in MapExplorer.
All three remain refused. Four of twelve template products ran.
None of the eleven examples ran. Execution is reported separately
from support, which requires a complete match with stock. No
application or default compiler changed.

In the geometry control, a button reset a size stored in view state.
Through CoreGraphics and Foundation, Chromium emitted the same
1,235-byte Wasm as native FTLS. The README example produced identical bytes.
Twelve draws and resets agreed.
Fresh and reused WasmKit instances each matched six draws and six
actions, including every return value and every byte of guest memory.
Notebook retained its last screen through three invalid edits.

SwiftPM passed 414 compiler tests, 11 inventory checks and 90
differential tests. Both correctness drivers, Bazel test suites and
Wasm package checks passed. Chromium ran the offline reopen and
recovery checks. All eight example diagnostics from the selected
graphs matched native FTLS. Rechecking the three sibling executables
gave the same bytes as before and refused stale selections before reads.

### Withhold only oversized products and targets

A manifest can describe up to 32 targets. An individual selection
still includes at most eight. Manifest.withheldTargets and
Manifest.withheldProducts name declarations that need more modules.
A product with several roots can exceed the limit even when its
roots fit separately. Selection fails at the product before granting
any sources or resources. The compiler still checks invalid edges,
ownership, duplicate names and cycles throughout the graph. An explicit
stack avoids recursing through long chains of unselected targets.

Stock SwiftPM built a package with 32 modules in a chain and four
products. The previous FTLS Worker refused even the eight-module
product. In native FTLS the one-module and eight-module products
matched the stock client on −1000, 0 and 232. The nine-module and
32-module products stayed withheld.

Chromium read 16 of 64 files for the eight-module product and
two for the leaf. Both images matched native FTLS and their outputs
matched SwiftPM. Neither oversized request read any sources, even
with a previous selection. Returning to the eight-module product
reproduced the same 962 bytes.

SwiftPM passed 415 compiler tests, 11 inventory checks and 90
differential tests. Both correctness drivers, Bazel test suites,
Wasm package checks, Chromium recovery and WasmKit fresh and reset
checks passed. The twelve Shaker template products and eleven
example products gave identical results to the previous build.

### Bind host-resolved Swift source libraries

A native host can select a scalar library and link it against
host-resolved Swift source packages. Each manifest is read in its
own package, with Swift tools 6.2 and Swift 6 required. Literal
HTTPS exact and from requirements are checked against every
incoming edge. Product roots define visible imports. The host
approves module membership and each delivery's bytes. FTLS checks
the grants, revision and digest tokens and retains byte comparisons
on reuse. No network, manifest execution or compiler fallback.

An isolated SwiftPM mirror supplied versions 1.2.3 and 1.2.4 of
a library with two exposed roots and one private dependency. The
app and both manifests stayed unchanged. Native SwiftPM, stock
Swift WASI and FTLS agreed on −1000, 0 and 232. Results changed
from −1995, 5 and 469 to −1991, 9 and 473. Chromium and WasmKit ran
both FTLS images and the restored original. The initial guest was
241 bytes with no imports. A second build reused all three library
objects. A stale delivery failed, and each release change invalidated
all three. A fresh build matched the incremental image exactly.

Stock denied internal access across modules and package access
across packages. It permitted package access within the dependency.
FTLS currently refuses package declarations even there. Stock's
shared module search path made the private transitive module
importable. FTLS deliberately grants imports of the product roots
only. The native API supports scalar libraries, with no change to
the Worker contract or default compiler.

Shaker independently encoded a common input fixture in five orders.
It matched Swift and Node at 293 bytes, including empty files,
Unicode and embedded zero bytes. Both hosts rejected the four
duplicate and alias cases. Digest agreement does not grant access.

SwiftPM passed 422 compiler tests, 11 inventory checks and 90
differential tests. Both Bazel test suites, both correctness drivers
and both Wasm package checks passed. The README client type-checked
against the SwiftPM library. The Worker kept identical results on
the twelve template products and eleven examples. The Chromium
offline reopen and recovery tests and WasmKit checks passed.

### Select executables from host-resolved packages

The native host can request a command or a SwiftUI snapshot by name
from a literal manifest with package dependencies. Only reached
dependencies need grants. A root Editor.swift may be withheld. The
host sees platform requirements and unassigned root paths before it
reads sources. The compiler still links only scalar library exports.
The Worker, app default and SDK bindings are unchanged.

Resolved source targets cannot claim an SDK module. This check
uses the pinned WASI inventory plus public library module names from
Isomer 0.87.1 and Shaker ddacb46d. It applies to the root, dependency
and private targets, before any source read, including case variants.
The error names the target in its own manifest. Only module names
are reserved. The list does not enable any extra import.

I used Shaker's unchanged Examples package at ddacb46d with a
41-file Swift inventory and a separate withheld Editor.swift.
Previously the local reader refused the dependencies argument on
line 20. The new native API selected eight independent executables,
reading exactly 22 sources in total. Each produced the same first
compiler diagnostic at the same location as the independent graph
test, apart from the package prefix. None of the eleven examples ran.
FallingVase, LivingRoom and PocketWatch needed a ShakerGeometry grant
through ScenePlayer. All three stopped before any source reads.

A separate package used the same external scoring library in a
command and a snapshot. An offline SwiftPM mirror supplied version
1.0.0. The command printed 5 and 13 in stock Swift and FTLS. The
snapshot showed Points 1, Points 5 and Points 13 after two taps in
Chromium with one stable button ID. WasmKit matched all three draws
and both actions, including the entire memory page in fresh and
reused instances. Stock SwiftPM checked the command. The snapshot
has no stock SwiftUI rendering comparison.

In a separate control, stock SwiftPM built a locally mirrored
dependency with Foundation, SwiftUI and ShakerMedia as its three
targets. Its client printed 1, 2 and 3. The previous FTLS library
selection refused Foundation but let the latter two through. The
resolved API now refuses all 57 module names and their lowercased
spellings. An unrelated module still passed.

The pin-update check follows Shaker's MODULE.bazel at a full Git
revision to the corresponding Isomer release. It confirmed 48 public
library modules. Combining them with the WASI names gives the 57 above.
A different Shaker commit with the same Isomer version, an older pin
using Isomer 0.86.1 and a missing ShakerMedia entry all failed the
check. Regeneration restored identical bytes. Stock SwiftPM also
refused the name Swift, reserved for the standard library. FTLS
reports that case separately.

SwiftPM passed 425 compiler tests, 11 inventory checks and 90
differential tests. Both Bazel suites and both correctness drivers
passed. The local Worker retained its previous results across all twelve
template products and eleven examples. Notebook matched twelve native
images and retained its screen after three invalid edits.

### Link three prebuilt Swift functions in memory

The [native trial](Tools/SDKLeaves/README.md) compiles an unchanged
Swift client with FTLS and links three original Wasm bodies from the
pinned CoreGraphics archive. It uses the actual Swift call signature
inside a standalone guest. The client calls CGRect.contains(CGPoint),
CGSizeEqualToSize and CGRect.offsetBy. Its harness exports flattened
doubles, a Boolean result or four doubles. No host imports are needed.

The offline tool uses stock Swift 6.4.2 and the published SDK to
describe each call. It checks the object type, code and features,
client IR, assembly and symbol graph. FTLS only accepts authenticated
inputs from the host. It rejects code that needs relocation or unknown
memory access. The indirect result requires a common final sequence
of four writes, each at a distinct verified offset. Swift sret and
used context or error lanes remain unsupported.

The partial CoreGraphics index occupies 3,969 bytes raw and 1,083
bytes with gzip level 6. The bodies occupy 249, 13 and 135 bytes.
Each linked guest occupies 605 bytes. This excludes the compiler,
the rest of the SDK and the Swift runtime. It provides no estimate
of a complete application download.

The stock client and the FTLS guest agreed on all 484 rows in Node,
Chromium and WasmKit, on fresh and reused instances. Exchanging the
two offset arguments also matched stock for all 484 rows, including
all four binary64 output fields. The edit reused all three bodies and
matched a fresh link. A stray brace left the prior guest intact.
Restoring the source restored identical bytes.

The experiment is internal and native only. No Worker integration,
SDK grants, template results or application defaults changed.

Fourteen focused tests passed. SwiftPM passed 439 compiler tests,
11 inventory checks and 89 differential tests. The optional
`applicationSources` test skipped because no corpus was set. Both Bazel suites
and both correctness drivers passed. The Worker results stayed at
4 of 12 template products and 0 of 11 Examples.

### Call a prelinked Swift SDK from an FTLS client

The [native profile trial](Tools/SDKProfile/README.md) compiles an
ordinary Swift function that constructs a Quaternion and rotates a
Vector3. FTLS resolves the two calls from a pinned index and the
provider's real Wasm exports. The index counts the full public overload
set for each supported name in the imported module's symbol graph.
FTLS rejects uncertain or competing overloads at the call. It emits
direct imports and checks the client's binding list, scratch range
and exact image before installation.
The library operates in memory. Stock Swift builds the SDK and independent
controls offline. The pinned layouts cover only these trivial values.

Node and Chromium each matched stock Swift on all 1,494 component
bit patterns over 166 rows for each of three clients. The original
client used 340 bytes. Negating the angle used 341. A missing member
left that client available. A separate non-unit quaternion input used
208 bytes. Both hosts terminated an endless loop in an isolated worker.

The four-library base had no host imports and a 32 MiB memory maximum.
Its tested build occupied 13,748,745 bytes raw and 4,009,871 with GNU
gzip level 6. The trial index used 1,605 and 608 bytes respectively.
These figures exclude the host and compiler. This experiment adds no
complete application, package grant or production Worker support.

All ten profile tests passed within the 449 SwiftPM compiler tests.
The 11 inventory checks, 89 differential tests, both Bazel suites and
both correctness drivers passed. The optional `applicationSources` test
skipped because no corpus was set. Worker coverage stayed at 4 of 12
template products and 0 of 11 Examples.

### Read a Swift static through its SDK addressor

The [native static trial](Tools/SDKProfile/README.md#read-an-owned-value-from-a-swift-static)
returns an owned Material from each of two ordinary Swift functions.
The SDK supplies the addressor and typed copy, take and destroy operations.
Two reads in one instance produced one initialization. Fresh instances
initialized independently. Node and Chromium matched the stock callers
on UTF-8 names, empty layers and nine sampled Float bit patterns.
Both engines trapped an overwrite and invalid disposal. An edit to
`Material.flax` named the missing Furniture import and kept the oak client.

The four-library base, including generated value operations and the
observer, occupied 13,750,471 bytes raw and 4,013,372 with GNU gzip
level 6. The index used 1,227 and 519 bytes respectively. The walnut
and oak clients used 314 and 311 bytes. The separate test build that
counts initializer calls is excluded. Only one client uses each instance.
Layer edits and live allocation accounting follow below.

All 452 compiler tests, including 13 profile tests, passed. Both Bazel
suites, both correctness drivers and 11 inventory checks passed. Of 90
differential tests, 89 passed and one skipped because no corpus was set.
A separate run of `applicationSources` matched both parsers on all seven
SDK client files, including the two edits that fail name resolution.
Worker coverage stayed at 4 of 12 template products and 0 of 11 Examples.

### Apply a finish without changing the original

The [owned method trial](Tools/SDKProfile/README.md#applying-a-finish-to-a-copy)
compiles the walnut expression from Console.swift, an edited literal and
a function that takes a Material and a Float. Their clients occupy 416,
416 and 360 bytes. The four-library provider including typed operations
and test observers occupies 13,751,695 bytes raw and 4,013,879 with gzip
level 6. Its index occupies 1,637 and 647 bytes. The separate allocation
and initializer test images are excluded.

Node and Chromium matched the stock zero-, one- and two-layer results
with both destruction orders and a heap-backed name. Each engine tracked
2,500 new blocks in 1,000 rounds. Every round returned to 14 live blocks
and zero tagged Swift objects after warm-up. Deliberately retaining a
String raised each count by one and releasing it restored both. An
independent check rejected eight altered symbol graphs, including an
extra overload. One client still owns each instance. The native trial
does not support scene builders, closures or Worker SDK imports.

All 454 compiler tests and 11 inventory checks passed. Both Bazel
suites and both correctness drivers passed. Of 90 differential tests,
89 passed and one skipped because no corpus was supplied. A separate
run of `applicationSources` matched all ten SDK client files across
both parsers. The Chromium and WasmKit regression checks passed.

### Call a client closure from a stock SDK

The [scoped callback trial](Tools/SDKProfile/README.md#scoped-sdk-callbacks)
starts at typed calls and captures an owned Material. FTLS emits the
callback bodies, context lifetime checks and table bindings. The test
SDK supplies a typed leaf operation and the adapter. Its symbol graph
admits three of eight declarations and refuses one each for escaping,
autoclosure, Sendable, async and throwing parameters.

Node and Chromium matched a stock Swift caller across 1,000 rounds
each of zero, one, two, nested and eight-deep calls. Every round returned
to the warm allocation counts. The zero-call control created 500 tagged
objects with alternating short and heap names. The twice-call control
created 3,500. Outer callbacks worked inside inner calls. Expired tickets,
mismatched slots and excessive invocation count or depth trapped.

| Artifact | Raw bytes | gzip -6 bytes | Published gzip bytes |
| --- | ---: | ---: | ---: |
| Trial provider including adapters and observers | 13,754,123 | 4,012,826 | — |
| Trial index | 3,026 | 980 | — |
| Zero or one call client | 555 | 378 | — |
| Two calls client | 556 | 381 | — |
| Nested client | 782 | 420 | — |
| Shaker 0.76.1 Swift frontend | 104,382,754 | 34,740,623 | 34,740,643 |
| Shaker 0.76.1 wasm-ld | 34,107,436 | 11,961,241 | 11,961,254 |
| Shaker 0.76.1 standard SDK bundle | 153,473,601 | 38,265,234 | 38,265,245 |

The comparison uses the [0.76.1 site archive](https://github.com/AttilaTheFun/shaker/releases/tag/v0.76.1)
with SHA-256 `f44d7ed845ae6cdd8b95359f727571f072c8609ea5f0954623add923738b696f`.
The middle column uses GNU gzip with `-n -6` on each raw artifact.
The site ships the standard toolchain separately from its FTLS paths.
It omits the optional local scene SDK. The trial excludes a browser
compiler, host, stock caller and instrumented twins. These rows cannot
establish a total download saving.

| Shaker ddacb46d | Running | Remaining boundary |
| --- | ---: | --- |
| Package template products | 4/12 | Library exports and editor projects |
| Examples | 0/11 | Three need ScenePlayer and rendering |
| Studio scene starters | 0/2 | Reading room needs Swift expression and SceneBuilder lowering. Stoneware adds inputs, Physics and Destruction. |

All 456 compiler tests and 11 inventory checks passed. Both Bazel
suites and both correctness drivers passed. Of 90 differential tests,
89 passed and one skipped because no corpus was supplied. A separate
run of `applicationSources` matched all ten SDK client files across
both parsers. The Chromium and WasmKit regression checks passed.

### Generate typed adapters from the pinned SDK

The [generator](Tools/SDKProfile/README.md#generate-sdk-families) admitted
77 of 363 direct public declarations across the four source modules.
These yield 193 typed bindings over 27 value types. Each direct declaration
has one outcome. The 173 synthesized projections are outside the denominator.

| Module | Direct | Admitted | Refused | Synthesized | Adapter object bytes | gzip -6 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Furniture | 28 | 9 | 19 | 95 | 5,494 | 1,939 |
| ShakerGeometry | 94 | 12 | 82 | 8 | 5,683 | 1,999 |
| ShakerMaterials | 50 | 24 | 26 | 13 | 22,827 | 5,795 |
| ShakerScene | 191 | 32 | 159 | 57 | 126,582 | 29,131 |
| Shared value operations | — | — | — | — | 7,959 | 3,149 |

| First refusal | Furniture | ShakerGeometry | ShakerMaterials | ShakerScene |
| --- | ---: | ---: | ---: | ---: |
| Declaration kind | 18 | 52 | 20 | 94 |
| Owner type | 1 | 9 | 1 | 12 |
| throws | 0 | 20 | 3 | 30 |
| mutating | 0 | 1 | 0 | 4 |
| @escaping | 0 | 0 | 0 | 1 |
| Constructor form | 0 | 0 | 2 | 1 |
| Builder control flow | 0 | 0 | 0 | 4 |
| Parameter shape | 0 | 0 | 0 | 3 |
| Parameter type | 0 | 0 | 0 | 6 |
| Property form | 0 | 0 | 0 | 2 |
| Result type | 0 | 0 | 0 | 2 |

Stock Swift resolved 14 distinct SDK declarations for the unchanged
[Reading room source](https://github.com/AttilaTheFun/shaker/blob/ddacb46de1261663fd4035785cbccd81aa079086/studio/App/SceneScript.swift#L8-L21).
Furniture contributes Chair and FloorLamp initializers and Material.spruce.
ShakerScene contributes four initializers, two enum cases, three Model
methods and two builder calls. SIL selects the generic buildExpression.
All 14 have bindings. Source lowering and executing this starter remain
open. The matrix is unchanged at 4/12 package products, 0/11 Examples
and 0/2 Studio starters.

| Artifact | Raw bytes | gzip -6 bytes | Published gzip bytes |
| --- | ---: | ---: | ---: |
| Generated provider including probes | 13,870,033 | 4,034,658 | — |
| Packaged index | 60,052 | 5,153 | — |
| Oak client | 206 | 174 | — |
| Imported spruce client | 205 | 172 | — |
| Shaker 0.76.1 Swift frontend | 104,382,754 | 34,740,623 | 34,740,643 |
| Shaker 0.76.1 wasm-ld | 34,107,436 | 11,961,241 | 11,961,254 |
| Shaker 0.76.1 standard SDK bundle | 153,473,601 | 38,265,234 | 38,265,245 |

The shipping comparison uses the same site archive and exclusions as
the callback trial. Per-module sizes are relocatable Wasm objects before
linking. They share code after linking and cannot be summed to estimate
download size. The provider grew by 21,832 compressed bytes.

All 457 compiler tests and 11 inventory checks passed. Both Bazel
suites and both correctness drivers passed. Of 90 differential tests,
89 passed and one skipped because no corpus was supplied. A separate
run of `applicationSources` matched all eleven SDK client files across
both parsers. The Chromium and WasmKit regression checks passed.

## Compile Studio's Reading room

The [native profile trial](Tools/SDKProfile/README.md#compile-a-studio-starter)
compiled the unchanged [Shaker starter](https://github.com/AttilaTheFun/shaker/blob/ddacb46de1261663fd4035785cbccd81aa079086/studio/App/SceneScript.swift#L8-L21)
directly from the pinned archive. Node and Chromium matched all 112
nodes and the rest of the decoded Scene against stock Swift before and
after moving the lamp from x = 0.42 to 0.74. The SDK encoded and decoded
each Swift value and verified equality. Six rejected edits or grant
changes left the last client intact. Restoring the source reproduced
identical Wasm. After warmup, 100 construct/dispose pairs returned to
20 live blocks and zero tracked Swift objects each time.

Stock Swift also rejects the unknown method, duplicated camera label
and payload-free enum case called as a function. It accepts contextual
`.walnut` without importing ShakerMaterials. This profile still requires
the explicit import and grant. It handles one capture-free trailing
builder and at most eight expressions.

Studio starters reach **1/2** for scene construction. Stoneware still
requires inputs, Physics and Destruction. Package products remain **4/12**
and Examples **0/11**. A rendered ScenePlayer frame, retained main-actor
callbacks, task lifetimes and a working SwiftUI app entry remain open.
The FTLS compiler ran natively. No browser compiler, runtime imports or
Shaker defaults changed.

| Artifact | Raw bytes | gzip -6 bytes | Published gzip bytes |
| --- | ---: | ---: | ---: |
| Scene provider including probes | 13,871,035 | 4,034,291 | — |
| Packaged index | 60,049 | 5,155 | — |
| Reading room client | 2,832 | 1,228 | — |
| Position edit client | 2,832 | 1,225 | — |
| Shaker 0.76.1 Swift frontend | 104,382,754 | 34,740,623 | 34,740,643 |
| Shaker 0.76.1 wasm-ld | 34,107,436 | 11,961,241 | 11,961,254 |
| Shaker 0.76.1 standard SDK bundle | 153,473,601 | 38,265,234 | 38,265,245 |

The same site archive excludes the optional scene SDK. The provider
and index are shared costs. The table excludes the FTLS compiler and
does not measure an end-to-end download saving.

All 459 compiler tests and 11 inventory checks passed. Both Bazel
suites and both correctness drivers passed. Of 90 differential tests,
89 passed and one skipped because no corpus was supplied. A separate
run of `applicationSources` matched all eleven SDK client files across
both parsers. The Chromium and WasmKit regression checks passed.

## Round Float literals like stock Swift

The scalar checker and both typed SDK profiles now round floating-point
literals through Double before narrowing to Float. This matters when
the intermediate value lands exactly halfway between adjacent Float
values. Integer tokens still round directly, including an unsigned zero
for `-0`. The floating token `-0.0` retains its sign. Scalar floating-point
overflow now produces signed infinity like stock Swift. FTLS does not
yet issue stock's loss-of-precision warnings. The SDK profiles continue
to require finite inputs.

All 29 Wasm results matched the stock Swift 6.4.2 bit patterns at
`-Onone` and `-Osize`. With the same fuel limit of 1,000,000, native and
Chromium-hosted FTLS emitted identical bytes for both client modules.
The package and Examples counts stayed at 4/12 and
0/11. The geometry, material, callback and Studio SDK fixtures and the
two Scoreboard clients retained their hashes. No golden file changed.
Rebuilding the compiler with the new rounding code changed the local
reactor SHA-256 prefix from `60145901f9af` to `552fe4daf915`.
The reactor grew by 686 bytes raw and 1,057 bytes at gzip level 6.

All 460 compiler tests and 11 inventory checks passed. Both Bazel
suites and both correctness drivers passed. Of 90 differential tests,
89 passed and one skipped because no corpus was supplied. A separate
run of `applicationSources` matched all eleven SDK client files across
both parsers. The Chromium and WasmKit regression checks passed.

## Stock control for retained main-actor callbacks

The [stock owner](Tools/SDKProfile/README.md#retained-owner-control)
stores, copies and replaces a synchronous throwing Swift closure.
It checks value capture after the original changes, concrete error
identity, cleanup after partial initialization, retired and foreign
tickets, recursion, exhausted generations and the limits of 64 live
boxes, 256 inline bytes and eight nested calls. A nonthrowing parameter
cannot report retirement and is refused by name.

Node and Chromium each ran one warmup and 64 repeats on both stock
Swift 6.4.2 reactors with zero host imports. The instrumented one
returned to 16 live blocks and one tracked Swift object after every
repeat. Sizes include the linked Swift runtime.

| Offline test artifact | Raw bytes | gzip -6 bytes |
| --- | ---: | ---: |
| Stock owner | 6,008,047 | 1,832,726 |
| Allocation-tracking twin | 6,009,058 | 1,833,167 |

This adds zero bytes to the shipped compiler, SDK or client. FTLS
lowering, executor delivery, cancellation and host replacement are
still open. Coverage stays at 1/2 Studio starters, 4/12 package
products and 0/11 Examples.

All 461 tests and 11 inventory checks passed. Both Bazel suites and
both correctness drivers passed. Of 90 differential tests, 89 passed
and one skipped because no corpus was supplied. A separate run of
`applicationSources` matched all eleven SDK client files across both
parsers.
