# Language and design

## Explicit profile

A module consists of one or more source files containing top-level functions.
A function can be public or unmarked. Both forms are exported by name. Names
must be unique across the module. Cross-file calls, recursion and forward
references work. Use unlabeled parameters such as `_ n: Int32`, a scalar
return type or Void, and an explicit return or a single result expression.

| Area | Supported |
| --- | --- |
| Integers | Int8, UInt8, Int16, UInt16, Int32, UInt32, Int64, UInt64, Int and UInt (32-bit on wasm32) |
| Other values | Float, Double, Bool, Void results |
| Bindings | Initialized, explicitly typed let and var, one per declaration, lexical scopes, assignment to mutable locals |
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

## Next steps

- Extend native/reference parser coverage with each language feature.
- Explore smaller invalidation units and parallel file checking for large
  Isomer builds. Keep Explicit predictable. Add Fast with forward inference
  and Compatible with a bounded constraint solver and search diagnostics.
- Add an ARM64 backend, register allocation and Mach-O emission. Compare
  calling conventions and layouts against official Swift before attempting
  mixed-toolchain library targets.
- Extend the subset with structs, SIMD and operator resolution for Three's
  Matrix4 tests. Add modules, ownership, ARC, generics and protocols for
  ThreeCore and Isomer. Measure compiler size and startup for Playground.
- Integrate the Wasm SDK and host exports for real Playground reactors.
  Add Bazel toolchain selection and self-hosting stages as the compiler and
  its parser dependencies enter the supported subset.
