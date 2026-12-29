# Experimental Linux ARM64 linker

This path creates a static, freestanding executable in the FTLS library.
The entry point is a unique top-level function with no parameters and an
Int32 result. The process exits using the returned value. Linux shells
report the low eight bits as the exit status.

```sh
swift build -c release
echo 'func entry() -> Int32 { 42 }' | .build/release/swiftc --target arm64-linux --link-entry entry --timings - -o /tmp/answer
/tmp/answer
echo $?
```

Only run the last two lines on a Linux ARM64 machine. The compiler can
emit the file on other hosts. The resulting file is owner-executable.
The existing `--target arm64-linux` command without an entry continues
to emit a relocatable object.

## Linux host links

The freestanding image has one read/execute load segment and requests a
nonexecutable stack. For a hosted application the final linker determines
segment permissions. For example, link a Swift client on Linux with

```sh
swiftc -use-ld=bfd -Xlinker -z -Xlinker separate-code main.swift Library.o -o client
readelf -lW client
```

On Linux ARM64 with Swift 6.4 and GNU ld.bfd 2.42, Swift emitted some
protocol conformance descriptors in a writable `.rodata` input section.
The default link placed that section and executable code in one writable,
executable `PT_LOAD`. This occurred in a stock Swift reference client
and in a mixed client using the Swift-built runtime. Inspect the final
ELF program headers even when the FTLS object's code section is read-only.

The SwiftPM tools, test targets and native benchmark clients on Linux
require GNU ld.bfd with support for `-z separate-code`. They select BFD
explicitly because some Swift distributions default to gold, which rejects
that option.
The benchmark harness also checks Linux client program headers before
running them. It uses GNU `readelf` to check the relocations in every
explicit object input. A PREL32 reference to Swift metadata that is
only defined in another image can fail a shared-library link. The check
requires a definition inside that object even when the test will link
the files into a single executable. Library consumers control their own
final link.

## Repeated builds

```swift
import FTLS
var session = Compiler().makeSession()
session.update(SourceFile(name: "Entry.swift", source: "func entry() -> Int32 { f() }"))
session.update(SourceFile(name: "F.swift", source: "func f() -> Int32 { 42 }"))
let first = try session.link(entry: "entry")
session.update(SourceFile(name: "F.swift", source: "func f() -> Int32 { 43 }"))
let edit = try session.link(entry: "entry")
print(edit.metrics.functionsLinked, edit.metrics.relocationsApplied) // 1 0
```

A server request with `"target":"arm64-linux"` and `"linkEntry":"entry"`
returns base64 in `executable`. Omitting linkEntry selects the usual object
or Wasm output. The CLI entry option uses the serial compiler.

The encoder hands the linker its arrays of little-endian instruction words
and call sites. A call stores a symbolic function index until layout is
known. The linker rounds each body up to 16 bytes. When the slot boundaries
are unchanged, it reuses unchanged functions and patches calls in rewritten
bodies only. A layout change rebuilds the whole image so cold and incremental
results remain byte-identical. For scalar edits with the same entry and a refreshed
declaration index, the compiler sends only changed files to the linker.
It checks each edited slot size before applying any updates. It rewrites
changed calls even if the target changed without changing the opcodes.
The metric `linkLayoutReused` distinguishes this path from scanning the
complete module. Changes to the entry, symbol table or file list, and
builds of value modules, still scan all slots.
Keeping an earlier artifact alive may cause a whole-image copy on write.
The metrics count rewritten functions and their call relocations, excluding
the startup stub. Linking time is separate from object encoding.

## Format and limits

The output follows the [ELF program header layout](https://gabi.xinuos.com/elf/07-pheader.html)
with a single read/execute PT_LOAD, a non-executable stack and no section
table. A startup stub calls the requested function and uses the
[Linux exit syscall](https://github.com/torvalds/linux/blob/master/include/uapi/asm-generic/unistd.h).
Direct BL displacements limit the image to less than 128 MiB.

This prototype has a fixed load address, no dynamic loader or libc, and
no support for linking arbitrary objects or libraries. Modules that import
math functions still need the ordinary object path and a system linker.
macOS also uses the existing object path and system linker. Wasm modules
already contain resolved function indices. Only execute code you trust.

## Deferred links with mapped input

```sh
echo 'func first() -> Int32 { 11 }
func second() -> Int32 { first() * 2 }' | .build/release/swiftc --target arm64-linux --emit-link-input - -o /tmp/math.ftli
.build/release/swiftc --target arm64-linux --from-link-input /tmp/math.ftli --link-entry second -o /tmp/math
```

The driver opens the file using Foundation Data with `.alwaysMapped`.
The library accepts a borrowed buffer and retains no pointers into it.
Keep the file unchanged for the duration of the call. This path skips
parsing, type checking and proof checking. Keep the artifact under the
same trust policy as executable code. The loader checks table bounds,
alignment, entry names, call sites and targets. It does not authenticate
code or verify arbitrary instruction sequences.

```swift
import Foundation
import FTLS
let mapped = try Data(contentsOf: url, options: .alwaysMapped)
let image = try mapped.withUnsafeBytes { try LinkInput.link($0, entry: "second") }
```

FTLI version 1 is a private Linux ARM64 module format. The first three
little-endian UInt32 values are magic 0x494c5446, version and function
count. Each function contributes three UInt32 values for its code length,
UTF-8 entry-name length and call count. The name and pairs of UInt32
call offset and target slot follow. Functions ineligible as process
entries store an empty name. Code starts at the next 16-byte boundary
and each function is padded to 16 bytes. The linker copies this region
into the final image once and fixes BL instructions there. A version
change requires regeneration. The format covers one complete module
and cannot combine independent libraries or retarget existing code.

## Observations on Nimbus Linux ARM64

Release build, Swift 6.4.2, six virtual CPUs and 8 GiB. Medians in ms.
The measured workloads use a generated entry that calls two functions.
The remaining functions are included but unreachable. There is no dead
stripping. This is a low-relocation benchmark on shared hardware.

| Functions including entry | Trials | Clean compile + link | Compile edit + link | Link phase on stable edits | Map + link existing FTLI |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 5,001 | 7 | 19.82 | 2.31 | 0.041 | 0.078 |
| 25,001 | 5 | 127.95 | 12.11 | 0.242 | 0.253 |

The first edit changes the layout, requiring a full relink. Each later
edit rewrites one function. Stable-edit phase medians average the middle
pair. Mapping starts with a warm, already compiled 300,176 or 1,500,176
byte file and includes opening it. Output stays in memory during timing.
The harness compares every result with a clean build and executes each
edited image outside the timer. The same file was visible in /proc/self/maps
in an independent Foundation check. These results do not show that mapping
beats a normal read on cold storage. [Raw trials](https://github.com/AttilaTheFun/ftls/blob/0f89f80216b8f6b2669ecdc7c4b4ae433ec57c7c/Documentation/Links.txt) include
per-stage times and counts. Ignore the generic lines/s field for links.

```sh
.build/release/Benchmarks --native-only --generated-only --functions 5000 --runs 7
.build/release/Benchmarks --native-only --generated-only --functions 25000 --runs 5
```

## Mapping versus a buffered read

A second benchmark exercises one direct call per generated function.
The functions form a balanced binary tree. An entry function calls the
root, and the generated program checks the result against an independent
breadth-first sum. Every function runs exactly once per execution.
Three paths consume the same serialized FTLI input, returning identical
ELF bytes. The benchmark compares every image with a direct link. On
Linux ARM64 it also executes each path's warm-up image before timing.

| Calls | FTLI bytes | Resident bytes | Map and link | Buffered read and link |
| ---: | ---: | ---: | ---: | ---: |
| 5,000 | 460,096 | 0.042 ms | 0.066 ms | 0.113 ms |
| 25,000 | 2,300,096 | 0.254 ms | 0.347 ms | 0.597 ms |
| 100,000 | 9,200,096 | 0.952 ms | 1.159 ms | 2.159 ms |

Release FTLS with default optimizations, Swift 6.4.2, six virtual CPUs
and 8 GiB on shared Nimbus Linux ARM64. Medians of 15 trials, rotating
the path that runs first. Other verification work ran on the lease.
[All observations](CallTree.txt) include the link phase separately.

Resident input is an existing byte array. Mapping uses Foundation Data
with `.alwaysMapped`. Buffered input opens a FileHandle and calls
`readToEnd()`. File timings include opening and releasing the input.
All paths include validation, text copying and call relocation. None
include source compilation, intermediate creation, output writes,
verification or program execution. The file is already warm. The
difference includes Foundation overhead and allocation behavior.
Keeping bytes resident was fastest on these workloads. Mapping helped
when reopening the file. Cold I/O and multi-module linking remain open.

```sh
swift build -c release
.build/release/Benchmarks --link-only --functions 100000 --runs 15
```
