# Language and design

## Explicit and Fast profiles

Both profiles use the same syntax tree. Explicit requires annotations on
local bindings. Fast can infer a binding from its initializer in one forward
pass. A concrete operand supplies context for a literal. Unconstrained
integer and floating literals default to Int and Double. Later uses never
change an established type, so `let n = 1` cannot satisfy an Int32 return.
Use `let n: Int32 = 1` in that case. Function signatures stay explicit.

A module consists of one or more source files containing top-level functions.
A function can be public or unmarked. Both forms are exported by name. Names
must be unique across the module. Cross-file calls, recursion and forward
references work. Use unlabeled parameters such as `_ n: Int32`, a scalar
return type or Void, and an explicit return or a single result expression.

| Area | Supported |
| --- | --- |
| Integers | Int8, UInt8, Int16, UInt16, Int32, UInt32, Int64, UInt64, Int and UInt (32-bit on wasm32, 64-bit on ARM64) |
| Other values | Float, Double, Bool, Void results |
| Bindings | Initialized let and var, one per declaration, lexical scopes, assignment to mutable locals |
| Control flow | if with optional braced else, while, return, calls |
| Arithmetic | Checked +, - and * for integers, /, integer %, wrapping &+, &-, &*, unary minus for signed and floating values |
| Predicates | Numeric comparisons, Boolean equality, !, short-circuit && and \|\| |
| Literals | Integer, floating and Boolean literals with type context from annotations, parameters, returns or concrete operands |
| Conversions | Float and Double construction from numeric values |

There is no overload search. The checker uses local context for literals
and requires matching operand types. It reports the first error. This is a
subset with its own acceptance rules. It does not implement Swift's full
diagnostics, literal inference or definite initialization analysis. Explicit
types avoid ambiguous literal expressions. The parser limits bracket nesting
and the adapter limits flat operator chains to 64 terms and folded expression depth to 64 levels. Split deeper
expressions into typed bindings. Unsupported features include
imports, classes, structs, tuples, arrays, strings, generics, protocols,
closures, macros, async functions, optional values, for loops, compound
assignments and user-defined operators. Use `x = x + 1` for an increment.

## Pipeline

1. **Parse.** NativeParser scans a contiguous UTF-8 view in a scoped
   withUTF8 closure. Its lexer has one token of lookahead, skips nested
   comments and scans long line comments in 16-byte chunks. Recursive
   descent parses functions and statements. Precedence climbing appends
   expressions directly into the file arena. Per-expression depth and
   statement nesting bounds protect worker stacks. The separate Reference
   package preserves the SwiftSyntax adapter and uses SwiftOperators
   to fold precedence. Parser implementations are trusted to produce
   well-formed FileTree nodes with valid children.
2. **Store.** Each file owns contiguous nodes and child IDs. UInt32 IDs,
   offsets and string-table indices avoid per-node object identities.
   Only diagnostics compute line and column. Names are interned per file.
3. **Index.** Ordered signatures define call indices. A duplicate name or
   unsupported type fails before body emission. The index permits mutual
   recursion across files without reparsing.
4. **Check and lower.** A noncopyable Checker tracks typed local slots and
   lexical scopes per function. Expressions produce a typed stack IR. A
   local pass folds wrapping integer literals and removes integer identities
   without removing potentially trapping operands. Logical operators lower
   to result-bearing conditional blocks. IR storage dies after each body.
5. **Encode.** Noncopyable byte buffers emit the Wasm header, deduplicated
   function types, function indices, named exports and length-prefixed code.
   Signed LEB128 carries integer immediates. Float bits are little endian.
   Two inline scratch-slot entries cover 32- and 64-bit overflow checks.
6. **Reuse.** A session caches parsed files and encoded bodies by file.
   A source edit evicts both entries for that file. The session rebuilds the
   declaration index and compares the entire ordered list of names and
   signatures. A change invalidates every cached body because calls contain
   numeric indices. Stable signatures allow unchanged files to bypass
   checking and code generation. The module is always reassembled. One-shot
   compilation skips the persistent body cache.

## Wasm contract

Output has no imports, start function, memory, runtime or WASI dependency.
It is a callable core Wasm module. It does not yet supply Playground's
Isomer reactor entry points. Each function takes and returns raw scalar
values. Pass canonical sign- or zero-extended i32 inputs for narrow integers
and 0 or 1 for Bool. Int64 and UInt64 use i64 (BigInt in JavaScript).
JavaScript reads i32 and i64 results as signed bit patterns. Reinterpret
unsigned results as needed. Float and Double map to f32 and f64.

Checked integer overflow, division by zero and signed minimum divided or
reduced modulo -1 trap. Narrow results are checked by comparison with their
extended form. Full-width add/sub use sign or carry checks. Full-width
multiplication checks the inverse division for a nonzero multiplier.
Wrapping operators truncate. Wasm sign-extension instructions are required.
Embedding applications should bound input sizes, compiler resources and
guest execution time. There is no execution sandbox in the compiler library.

## ARM64

The backend selects instructions directly from typed stack IR. It writes
little-endian 32-bit A64 instructions without assembly text. Leaf parameters
and locals reuse argument registers when possible. Five evaluation stack
positions map to volatile registers in each bank. Two alternating registers
hold deeper operands while loading spills. Non-leaf functions keep locals in
frame slots, save live temporaries across calls and restore x29/x30 on exit.
The platform register x18 is reserved. Frames stay 16-byte aligned.

The scalar C interface follows [AAPCS64](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst)
with [Apple's ARM64 conventions](https://developer.apple.com/documentation/xcode/writing-arm64-code-for-apple-platforms).
Integer and FP arguments use separate banks. On Apple platforms, overflow
arguments use their natural alignment on the stack. On Linux each takes
an eight-byte slot. No variadic functions, unwind tables or debug data are
emitted. The current backend diagnoses frames above 32 KiB, stack arguments
above 4,080 bytes and branches beyond the selected immediate range.

Branches within functions are resolved by instruction index. Calls between
functions use relocations, even in the same object. The cache stores each
function's instruction words and relative call sites. A fresh object layout
recomputes symbol and relocation offsets after edits. The Mach-O writer
emits __TEXT,__text and external BRANCH26 references. The Linux writer
emits .text and .rela.text, using [R_AARCH64_CALL26](https://github.com/ARM-software/abi-aa/blob/main/aaelf64/aaelf64.rst).
Compiler errors never invoke a fallback assembler, compiler or linker.
Only the verification and benchmark hosts link and execute objects.

## Next steps

- Extend native/reference parser coverage with each language feature.
- Explore smaller invalidation units and parallel file checking for large
  Isomer builds. Keep Explicit predictable. Explore Compatible with a bounded constraint solver and search diagnostics.
- Expand the scalar interface toward Swift calling conventions and data
  layout, testing against official Swift before mixed-toolchain targets.
- Extend the subset with structs, SIMD and operator resolution for Three's
  Matrix4 tests. Add modules, ownership, ARC, generics and protocols for
  ThreeCore and Isomer. Measure compiler size and startup for Playground.
- Integrate the Wasm SDK and host exports for real Playground reactors.
  Add Bazel toolchain selection and self-hosting stages as the compiler and
  its parser dependencies enter the supported subset.
