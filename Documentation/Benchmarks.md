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
