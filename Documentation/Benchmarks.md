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
