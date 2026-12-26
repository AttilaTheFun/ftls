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
results remain byte-identical. The linker scans all slots on each edit.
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
