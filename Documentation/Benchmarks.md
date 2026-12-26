# Linux ARM64 · Edits after integrating the linker

The release compiler ran on shared Nimbus Linux ARM64 with Swift 6.4.2,
six virtual CPUs and 8 GiB. This measurement includes the scalar linker
update and precedes the policy cases and loop jumps. The subsequent
release build with both features produced a 7,121,584-byte FTLS driver,
1,657,656 bytes after GNU strip. Those sizes exclude shared libraries.
These are medians of seven in-process trials
in milliseconds. [Individual samples](Incremental.csv) include phase
counters in nanoseconds, output bytes and cache statistics. In parallel
builds checking and encoding sum the worker times. The earlier results
below track individual changes on different leases. They are historical
observations, not paired trials against this revision.

| Generated lines | Output | Clean serial | Clean four tasks | Edit |
| ---: | --- | ---: | ---: | ---: |
| 20,000 | Wasm | 19.56 | 9.73 | 0.339 |
| 20,000 | ELF object | 22.00 | 12.19 | 0.319 |
| 20,000 | Linux executable | 21.62 | — | 0.281 |
| 100,000 | Wasm | 101.25 | 45.93 | 0.569 |
| 100,000 | ELF object | 107.36 | 55.88 | 0.533 |
| 100,000 | Linux executable | 105.52 | — | 0.521 |

FTLS Explicit with default optimization. One literal changes in the first
of 50 or 250 files of 100 functions each. The executable adds one entry
function with two calls. Each edit includes updating the session and
returning a complete byte array. Verification runs outside the timer.
All parallel and edited results matched clean builds. Each linked image
also ran on Linux. Edits return independent snapshots. The benchmark
releases the previous edited snapshot before the next trial.

For the 100,000-line ELF object, the first edit changed the size and took
3.612 ms. The executable kept the same 16-byte slot boundaries, even for
the first edit. All seven executable edits rewrote just one function and
left the two existing calls intact. The linker checked the edited file
only. The `link.mapped` rows time reopening and linking the intermediate,
without recompiling any source. For a denser test see the
[balanced call trees](Linking.md#mapping-versus-a-buffered-read).

```sh
swift build -c release
.build/release/Benchmarks --generated-only --jobs 4 --functions 5000 --runs 7
.build/release/Benchmarks --generated-only --jobs 4 --functions 25000 --runs 7
```

# Apple Silicon · Combined compiler and ThreeCore checks

On a Nimbus macOS ARM64 VM with Xcode 27.2, FTLS compiled the generated
5,000 functions (20,000 lines) to Mach-O in 16.75 ms in process on
one thread, about 1.19 million lines per second. With four tasks it took
12.20 ms. The first edit changed code size and took 0.920 ms. The next
two took 0.267 and 0.270 ms. These are release builds of FTLS.
[Timing samples and command](AppleSilicon.txt) include startup for the
separate CLI comparisons below. Each column shows the median of three
trials, except for the object size, which was constant.

| Mode | CLI compile to object | Object bytes | Million-iteration recurrence |
| --- | ---: | ---: | ---: |
| FTLS Explicit --no-optimize | 27.09 ms | 314,203 | 3.154 ms |
| FTLS Explicit default | 28.67 ms | 277,819 | 2.271 ms |
| Swift -Onone | 2,531.90 ms | 648,520 | 5.495 ms |
| Swift -O | 3,476.30 ms | 308,376 | 1.197 ms |
| Clang -O0 | 177.08 ms | 517,944 | 3.318 ms |
| Clang -O2 | 652.44 ms | 377,936 | 1.194 ms |

For the 183-line ThreeCore subset, FTLS Fast took 0.886 ms clean and
0.265 ms after a probe edit in memory. The one-shot CLI took 9.81 ms
versus 218.73 ms for Swift -Onone. Swift's separate incremental driver
took 168.23 ms for a one-file rebuild including startup and file I/O.
The larger correctness workload exercised all 5,598 cases per mode
including Rotation and geometry. Both FTLS modes agreed exactly with
Swift -Onone. One timing of the transform kernel took 0.585 ms for
FTLS default, 2.902 ms with optimization disabled and 0.213 ms with
Swift -O. FTLS supports a much smaller language and uses a private
aggregate convention. These timings do not predict app build times.

# Linux ARM64 · Patching scalar object text

FTLS Explicit with the default optimizer on a Nimbus Linux ARM64 lease
using Swift 6.4.2, six virtual CPUs and 8 GiB. Release build, serial
workload on a shared machine. Times are milliseconds. The session
recompiled exactly one function from the first file in each trial. It
returned a complete ELF object and checked it against a clean build
outside the timer. [Raw observations](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/[ObjectEdits.txt](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/ObjectEdits.txt)) include the
`objectLayoutReused` counter. Other verification work ran concurrently.

| Generated lines | Clean median | First edit | Six subsequent edits | Overall edit median |
| ---: | ---: | ---: | --- | ---: |
| 20,000 | 20.84 | 0.933 | 0.292, 0.288, 0.401, 0.284, 0.286, 0.284 | 0.288 |
| 100,000 | 111.07 | 3.122 | 0.462, 0.498, 0.495, 0.486, 0.509, 0.484 | 0.495 |

The first edit replaces a wrapping addition of zero, eliminated in the
clean build. The function grows and the writer rebuilds the entire
layout. Subsequent immediate changes keep sizes and relocations stable
and require only a text update. An outstanding snapshot can impose a
copy of the entire byte array. The harness discards each edited artifact
before the next iteration. These are in-memory latency observations.

# Linux ARM64 · Conditional assignment and immediate arithmetic

On the same recurrence as the paired mode trial below, FTLS now emits
a shifted add for wrapping multiplication by 33 and selects the updated
value with CSEL. In the one-million-iteration loop the median fell from
3.204 ms with optimizations disabled to 2.278 ms with the default optimizer.
Swift -O ran in 1.196 ms. The source-level assignment can execute early
only when all operations are pure and nontrapping. This excludes checked
addition even if it looks cheap. The two FTLS modes are measured together
on the same revision. The older table below predates this optimization.

Swift 6.4.2, release build on a shared Nimbus Linux ARM64 machine with
six virtual CPUs and 8 GiB. Other verification work ran concurrently.
Seven samples after a warm-up, in milliseconds, with each result verified.
Use the full CLI path to distinguish FTLS from the host Swift compiler.

```text
$ .build/release/Benchmarks --native-only --driver .build/release/swiftc --functions 200 --runs 7 --compare
runtime .build/release/swiftc --target arm64-linux --no-optimize executable_bytes=70696 ms=[3.668458, 3.161166, 3.228416, 3.203833, 3.1365, 3.359708, 3.054208]
runtime .build/release/swiftc --target arm64-linux executable_bytes=70696 ms=[2.266917, 2.278459, 2.324625, 2.372291, 2.2675, 2.496542, 2.274042]
runtime swiftc -parse-as-library -Onone -c executable_bytes=73152 ms=[5.482458, 5.778542, 5.555542, 5.663083, 5.366542, 6.576583, 5.647417]
runtime swiftc -parse-as-library -O -c executable_bytes=73128 ms=[1.21425, 1.208583, 1.190875, 1.189709, 1.198667, 1.196417, 1.189584]
runtime clang -O0 -c executable_bytes=70800 ms=[3.276917, 3.307666, 3.2645, 3.25675, 3.290166, 3.2875, 3.276167]
runtime clang -O2 -c executable_bytes=70800 ms=[1.370625, 1.34675, 1.225667, 1.184417, 1.205375, 1.220708, 1.560625]
```

# Linux ARM64 · Incremental scalar index

After caching the scalar index and Wasm header, a Nimbus ARM64 run
used Swift 6.4.2, six virtual CPUs and 8 GiB. The FTLS library used
the Explicit profile with default optimizations in a single thread.
Times are medians in milliseconds. [Raw trials](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/[IndexTrials.txt](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/IndexTrials.txt)) include
phase timings. The host was shared and other verification work ran on
the lease. The earlier trials below used different machines and revisions.

| Generated lines | Trials | Wasm clean | Wasm edit | ELF object clean | ELF object edit | Compile and link clean | Compile and link edit |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 20,000 | 7 | 19.28 | 0.321 | 22.03 | 0.875 | 19.88 | 0.463 |
| 100,000 | 5 | 92.17 | 0.444 | 99.28 | 3.049 | 97.72 | 1.038 |

Each edit changed one literal in the first 100-function file. In the
100,000-line Wasm and object runs, FTLS reparsed that file, refreshed
100 declarations, skipped 24,900 and reused 24,999 bodies. The median
Wasm edit spent 0.059 ms indexing. ELF serialization accounted for
2.575 ms of the median object edit. Direct executable linking avoids
writing the object and symbol tables and adds one entry function with
two calls. Every edited result was compared byte for byte with a clean
build outside the timed section. The executable was run as well.
These in-memory measurements omit process startup and disk I/O.

```sh
swift build -c release
.build/release/Benchmarks --generated-only --runs 7 --functions 5000
.build/release/Benchmarks --generated-only --runs 5 --functions 25000
```

# Linux ARM64 · Function reuse and native comparisons

The release compiler, with FTLS optimizations enabled unless indicated, ran on a shared Nimbus Linux arm64 lease with eight
virtual CPUs, 10 GiB RAM, Swift 6.4.2, Node 18.19.1 and WABT 1.0.34.
[Raw observations](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/LinuxARM64.txt) include all trials, including outliers.
Times are milliseconds. These measurements precede the proof plugin and
integrated linker experiments.

## Library builds

The generator writes 100 four-line functions per source file. Each uses
a UInt32 parameter, local and two wrapping operations. A clean build
includes parsing, indexing, checking, optimizing and emitting all bytes.
An edit changes a single literal. The session reparses one file, reuses
all but one function, reindexes and returns a complete module. Each
parallel trial checks byte equality with the serial output.

| Lines | Output | Serial | Four tasks | Edit | Bodies reused |
| ---: | --- | ---: | ---: | ---: | ---: |
| 20,000 | Wasm | 20.55 | 10.50 | 3.01 | 4,999 |
| 20,000 | ELF | 21.74 | 12.83 | 3.21 | 4,999 |
| 100,000 | Wasm | 95.73 | 45.80 | 15.47 | 24,999 |
| 100,000 | ELF | 103.08 | 57.86 | 15.67 | 24,999 |

These are medians of five. In a separate seven-run serial trial of
20,000 lines, Wasm reached 1.11 million lines/s. ELF reached 0.89 million.
The table below shows the phase counters from the median latency samples.
The remainder includes harness, teardown and timing costs. RSS peaked at
60,396 KiB for the serial harness and 203,768 KiB for the 100,000-line
harness, including source generation, caches, multiple outputs and the
native verification subprocesses. These figures do not isolate library RSS.

| Output | Parse | Index | Check and IR | Encode | Total | Edit total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Wasm | 8.17 | 1.24 | 5.77 | 1.70 | 17.95 | 2.20 |
| ELF | 9.42 | 1.92 | 7.15 | 2.78 | 22.45 | 2.79 |

## Native command-line builds

FTLS compiles a numeric subset of Swift. Official Swift compiles the
same input using its full language frontend. Each process reads one file with 5,000 similar functions and writes its
compile-only output. Five warm-filesystem runs per tool, new process each
time, no final link. Wall times include GNU time, process launch and file
I/O. Peak RSS is the median of GNU time's maximum resident set readings.
The language, frontend work, debug info, optimization defaults and output
formats differ. No tool is forced to use a single worker.

| Tool | Mode | Median ms | Peak KiB | Output bytes |
| --- | --- | ---: | ---: | ---: |
| FTLS | --no-optimize | 29.62 | 25,272 | 349,488 |
| FTLS | default optimizer | 28.66 | 25,272 | 349,480 |
| Swift 6.4.2 | -Onone | 2,619.47 | 270,436 | 1,293,752 |
| Swift 6.4.2 | -O | 3,229.29 | 279,004 | 813,536 |
| Clang 21 | C -O0 | 204.12 | 85,844 | 593,528 |
| Clang 21 | C -O2 | 775.78 | 214,256 | 433,520 |
| FTLC 0.4.24 | C++ -O0 | 14.62 | 39,668 | 407,672 |
| FTLC 0.4.24 | C++ -O3 | 14.15 | 39,668 | 407,672 |
| Go 1.22.2 | tool compile -N -l | 229.05 | 127,628 | 6,049,458 |
| Go 1.22.2 | tool compile | 261.26 | 135,724 | 7,892,580 |
| Rust 1.75.0 | lib, opt-level=0 | 514.93 | 190,452 | 1,082,280 |
| Rust 1.75.0 | lib, opt-level=3 | 1,213.75 | 338,704 | 1,062,280 |
| Zig 0.15.2 | Debug | 415.41 | 174,976 | 1,923,176 |
| Zig 0.15.2 | ReleaseFast | 1,396.15 | 286,456 | 2,475,176 |

The [paired runs](Modes.txt) used a fresh lease with the same Swift,
Go, Rust, FTLC, Zig and Clang versions, CPU count and memory allocation.
Rust disabled overflow checks in both modes. FTLS used Explicit typing.
Both compiler launches and runtime observations varied across leases.
The original [single-mode run](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/LinuxARM64.txt) remains available.

**FTLC's -c file in both modes contains a private .ftlc.tu intermediate** inside ELF.
It has no native text or linkable function symbols in this test. Go emits
a package archive. These rows measure the respective compile-only commands
and should not be used to rank native code generation speed. Swift's
general-purpose compiler handles much more of the language than FTLS.

In the first measurement series, the FTLS CLI measured 6,388,048 bytes, 1,448,024 after strip. FTLC was
20,969,168 bytes and the Swift frontend was 208,646,736 bytes in addition
to its 35,036,392-byte driver. These exclude libraries, SDKs, other tools
and caches. The raw executable sizes on PATH sometimes measure only a shim.

## Runtime

One million iterations of a wrapping UInt32 recurrence with an
input-dependent branch. Each implementation checks every result against
an independent Swift calculation, discards seed zero as warm-up and times
five more seeds. Timing excludes process launch and linking. The C host
calls a separately compiled function, except that FTLC compiles and links
its own host from the same C source. Go uses its own noinline function and
clock. Executable sizes include the timing host and vary with linkage.

| Implementation | Median ms | Executable bytes |
| --- | ---: | ---: |
| FTLS --no-optimize | 3.154 | 69,816 |
| FTLS default optimizer | 3.197 | 69,816 |
| Swift -Onone | 6.016 | 73,400 |
| Swift -O | 1.196 | 73,400 |
| Clang -O0 | 3.287 | 69,896 |
| Clang -O2 | 1.223 | 69,896 |
| FTLC -O0 | 3.224 | 6,208 |
| FTLC -O3 | 1.414 | 4,160 |
| Rust opt-level=0 | 3.355 | 70,008 |
| Rust opt-level=3 | 1.223 | 70,008 |
| Zig Debug | 3.487 | 72,248 |
| Zig ReleaseFast | 1.205 | 72,320 |
| Go -N -l | 3.595 | 1,953,247 |
| Go default | 1.179 | 1,953,394 |

These are the paired mode trials in [the comparison log](Modes.txt).
Both Rust builds disable overflow checks. The Go host uses `go build`
and the Go debug flags apply to the measured package. At this revision
FTLS generated a data-dependent branch inside the loop. Its optimizer
made little difference here. The optimized Swift, Clang, Rust, Zig, Go
and FTLC loops all ran faster than FTLS on this workload.

## Real Swift source

Using FTLS Fast with default optimizations, the 183-line Matrix4, RotationSubset and Probes build took 0.798 ms in
memory. A body edit took 0.273 ms, reusing 19 of 20 bodies. Every edited
object was compared byte for byte with a clean build. The one-file FTLS
CLI median was 8.37 ms and Swift -Onone took 148.40 ms. Incremental Swift
-Onone with three files and an output file map took 257.12 ms on its first build
and 87.62 ms per edit, touching only Probes.swift.o. Only CLI measurements
include process launch and disk I/O.

In the larger full Rotation workload, FTLS completed 100,000 transforms
in 0.57 ms on ARM64 and 0.69 ms in Node, versus 2.89 and 1.23 ms with
FTLS optimizations disabled. Swift -O took 0.24 ms. Those are single
observations, including JavaScript engine warm-up for Wasm. Both FTLS
modes passed all 5,330 checks on both targets. See the
[Wasm rounding experiment](../Tests/Rotation/README.md).

```sh
swift build -c release
.build/release/Benchmarks --driver .build/release/swiftc --functions 5000 --runs 5 --jobs 4 --compare
/usr/bin/time -f 'peak_kib=%M' .build/release/Benchmarks --generated-only --functions 5000 --runs 7
/usr/bin/time -f 'peak_kib=%M' .build/release/Benchmarks --generated-only --functions 25000 --runs 5 --jobs 4
```

# Apple Silicon · ThreeCore and generated modules

On an Xcode 27.2 Nimbus VM with six virtual CPUs and 16 GiB, both FTLS
modes matched all 5,330 results of Swift -Onone on the complete Matrix4,
Rotation and value tests. The approximate maximum absolute difference
between Swift -O and -Onone was 8.94e-8. The 100,000-transform loop took
2.73 ms unoptimized, 0.57 ms optimized and 0.21 ms with Swift -O in one
sample. FTLS emitted 50,449 and 38,169 bytes of Mach-O respectively.

The following are medians of three release runs, in milliseconds. Each CLI
measurement includes launch, input, compilation and object output. The
library receives the same Swift source in memory. Generated builds have
5,000 functions, 20,000 Swift lines. The smaller 183-line compilation
fixture is Matrix4, RotationSubset and Probes. It was measured before
body-level reuse for value modules. Both rows use the same input for FTLS
and the official Swift compiler. Clang gets equivalent C arithmetic.

| Workload | Library | 4 tasks | Library edit | FTLS CLI | Apple swiftc -Onone | Apple Clang -O0 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Generated | 17.92 | 11.74 | 2.29 | 29.58 | 2,426.19 | 196.64 |
| ThreeCore subset | 0.97 | — | 0.87 | 10.99 | 222.36 | — |

The generated edit reused 4,999 bodies. The ThreeCore edit rechecked all
20 functions at this revision. With a three-file incremental output map,
Apple swiftc took 393.54 ms initially and a median of 172.64 ms per edit,
rewriting only Probes.swift.o. This includes process startup and filesystem
work. The library edit metric excludes those costs. The one-file ThreeCore
object sizes were 25,562 bytes for FTLS and 60,032 for Apple Swift. The
release FTLS driver was 2,466,328 bytes excluding dynamic libraries. Apple
tool shims on PATH do not represent compiler footprint.

```sh
swift build -c release
.build/release/Benchmarks --native-only --driver .build/release/swiftc --functions 5000 --runs 3 --jobs 4 --compare
```

# Native ARM64 · Milestone 2B

On a Nimbus Apple Silicon VM with Xcode 27.2 (six virtual CPUs and 16 GiB),
FTLS emitted a 314,195-byte Mach-O object for the same 5,000 generated
functions. The in-process measurements include compilation from in-memory
source and object serialization. The CLI comparison writes one input file
before the timer and measures process launch through exit and object output.
It omits linking. Driver overhead, frontend scope, metadata and optimization
policies differ. Times are milliseconds.

| Build | Observations | Median |
| --- | --- | ---: |
| FTLS library, clean | 17.74, 15.92, 16.77 | 16.77 |
| FTLS library, edit | 2.28, 2.24, 2.18 | 2.24 |
| FTLS CLI | 101.81, 98.26, 99.21 | 99.21 |
| Apple swiftc -Onone | 2353.46, 2323.92, 2262.94 | 2323.92 |
| Apple Clang -O0 | 248.14, 244.55, 235.88 | 244.55 |

The median library run took 6.64 ms parsing, 1.19 ms indexing, 5.89 ms
checking and lowering, 2.23 ms encoding. Clean throughput was 1.19 million
generated Swift lines/s on a single thread. In the linked example suite,
100 iterations of the eight calls averaged 0.269 ms per iteration for
FTLS, 0.648 ms for swiftc -Onone and 0.115 ms for swiftc -O. These are
short microbenchmarks. The Swift loop and independent C caller have
different call overheads. Both verify the results before timing.

```sh
swift build -c release
.build/release/Benchmarks --native-only --driver .build/release/swiftc --functions 5000 --runs 3 --compare
```

On ARM64 Linux and macOS, the verification harness compiles one C caller
and links it to objects emitted by FTLS. The host checks all 5,248 integer
cases with the official Swift fixed-width arithmetic oracle, catches expected
trap signals, and checks recursion, FP comparisons including NaN, stack
arguments, deep spills, calls and conversions. In both optimization modes
the example outputs agree with official Swift. The CLI and library
produce identical bytes. Omit --native-only to include Wasm execution.

# Native parser · Milestone 2A

On a Nimbus Linux arm64 lease (8 virtual CPUs, 16 GiB, Swift 6.4.2),
the release build took a median **17.38 ms** for a fresh compilation of
the original 20,000-line workload on a single thread, or **1.15 million
lines/second**. A one-file edit took a median **2.23 ms**. The clean run
at the median spent 7.98 ms parsing into arenas, 1.25 ms indexing,
5.84 ms checking and building IR, and 1.55 ms encoding. Output was 148,728
bytes. The unstripped CLI was 4,576,928 bytes including ArgumentParser.
This workload consists of repetitive numeric functions. It cannot predict
performance on an application with frameworks and generic code.

```sh
swift build -c release
.build/release/Benchmarks --driver .build/release/swiftc --functions 5000 --runs 7
```

| Build | Seven observations (ms) |
| --- | --- |
| Clean | 18.35, 16.66, 17.11, 16.25, 18.86, 17.38, 17.59 |
| Edited | 2.13, 2.18, 2.17, 2.82, 2.23, 2.43, 2.36 |

# Milestone 1 measurements

These are baseline measurements of the first merged version (`0bc7262`),
before the Apple compatibility follow-up switched to per-expression folding.
They were collected on a shared Nimbus Linux arm64 host.
They describe generated numeric functions, not application or SwiftUI builds.
The compiler itself was built in release mode using Swift 6.4.2. The lease
had eight virtual CPUs and 16 GiB of RAM. Node 18.19.1 and WABT 1.0.34
checked the Wasm. Run from the repository root with official swiftc on PATH.

```sh
swift build -c release
.build/release/Benchmarks --driver .build/release/swiftc --functions 5000 --runs 3 --compare
/usr/bin/time -v .build/release/Benchmarks --generated-only --functions 5000 --runs 3
```

The second command starts with validation. The third uses GNU time and
excludes the external reference compilers and runtime from the memory
measurement. For larger workloads change --functions. The comparison flag
skips tools absent from PATH. Use a fixed machine and repeated runs for
regression testing.

## Clean and edited builds

The harness generates 5,000 public functions with a parameter, typed local,
wrapping multiplication and wrapping addition. Each is four Swift lines.
The 50 files are held in memory. A clean build starts fresh from source.
An edit replaces a literal in one function of the first 100-function file
in a warmed session. It reparses one file, reuses 4,900 function bodies,
reindexes all signatures and returns a complete new module.

| Operation | Three observations (ms) | Median (ms) | Output bytes |
| --- | --- | ---: | ---: |
| Clean, 20,000 lines | 164.00, 193.28, 180.79 | 180.79 | 148,728 |
| Edit, 400 lines reparsed | 9.02, 5.40, 6.46 | 6.46 | 148,732 |

The median clean run reached 110,627 lines/s. Its phase counters were
171.32 ms for parsing including precedence folding and AST conversion,
1.57 ms indexing, 5.58 ms checking and optimized IR, and 1.46 ms encoding.
Session bookkeeping, timing and teardown account for the remainder.
Parsing and conversion used about 95% of the clean time. Instrument those
separately before deciding whether to replace the parser.

The edited run's throughput field uses the entire project size as its
numerator. Use edit latency and the reuse counters when comparing changes.
The generated-only process peaked at 35,224 KiB RSS, including generated
sources, cached trees, compiled bytes, the compiler and the harness.

## Other compilers

These timings answer a different question. Each tool starts a new process
and reads one file containing the equivalent 5,000 exported functions.
Each produces its native Linux arm64 object or archive on disk without
linking. The FTLS rows above include neither process startup nor disk I/O,
and target Wasm. Languages, binary formats, optimization defaults and
generated debug information also differ. No speedup ratio follows from
these numbers. The exact invocations and generators live in
[Measure.swift](../Sources/Benchmarks/Measure.swift).

| Tool | Mode | Median of 3 (ms) | Output bytes |
| --- | --- | ---: | ---: |
| Swift 6.4.2 | -Onone -c | 3,172.90 | 1,293,752 |
| Clang 21.0.0 | C -O0 -c | 256.04 | 593,528 |
| FTLC 0.4.24 | C++ -O0 -c, experimental arm64 | 66.48 | 407,672 |
| Go 1.22.2 | tool compile -N -l | 260.99 | 6,049,458 |
| Rust 1.75.0 | library object, overflow checks off | 522.46 | 1,082,280 |
| Zig 0.15.2 | build-obj Debug | 450.84 | 1,923,176 |

## Correctness and execution

[Verify.swift](../Sources/Benchmarks/Verify.swift) compiles the same four
example files with official Swift and FTLS. Node independently validates,
instantiates and executes the FTLS module with optimizations disabled and
enabled. The outputs matched on both runs. The eight calls returned
6765, 3628800, 168, 61156, 128, 1, 7 and 0 in probe order. The module was
1,181 bytes in both modes. The average over 100 iterations of all eight
calls was 0.193 ms without IR simplifications and 0.174 ms with them.
This includes JavaScript call overhead and runtime warmup. The examples
do not exercise a material size reduction, so timing variation here is
weak evidence for optimization effects.

An independent BigInt oracle checks 5,248 operand/operator combinations
per optimization mode for all eight fixed-width integer types, including
trap behavior. The harness also tests precedence, short-circuiting,
shadowing, void calls, implicit returns and integer limits. With --driver
it checks that CLI and library bytes agree and that a streaming session
survives malformed JSON, invalid Swift and an excessively deep expression.
