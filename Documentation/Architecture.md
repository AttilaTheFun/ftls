# Language and design

## Type checking profiles

All three profiles use the same syntax tree. Explicit requires annotations on
local bindings. Fast can infer a binding from its initializer in one forward
pass. A concrete operand supplies context for a literal. Unconstrained
integer and floating literals default to Int and Double. Later uses never
change an established type, so `let n = 1` cannot satisfy an Int32 return.
Use `let n: Int32 = 1` in that case. Function signatures stay explicit.

Compatible (`--compatible`) adds a bounded local search among concrete
overloads. It uses the expected result, labels, known argument types,
literal representability and default literal types. A free function can
be overloaded by result. Each function may visit at most 256 alternatives
by default. Set `--inference-limit N` or `Configuration.inferenceLimit`
to change it. Equally ranked matches and exhausted searches are diagnosed.
The selected call is fully checked and arguments are lowered once. Generic
constraints and global inference across statements remain future work.

A module can contain multiple files. Functions can be public or unmarked.
An unnamed compilation exports a unique top-level name directly. Named
ARM64 modules use the interface described in [Applications](Applications.md). Overloads and methods have
compiler-generated symbols. Cross-file calls, recursion and forward references
work. Use an explicit return or a single result expression.

| Area | Supported |
| --- | --- |
| Integers | Int8, UInt8, Int16, UInt16, Int32, UInt32, Int64, UInt64, Int and UInt (32-bit on wasm32, 64-bit on ARM64) |
| Other values | Float, Double, Bool, Void results |
| Bindings | Initialized let and var, comma-separated bindings, lexical scopes, assignment to mutable locals |
| Control flow | if with optional braced else, while, return, calls |
| Arithmetic | Checked +, - and * for integers, /, integer %, wrapping &+, &-, &*, unary minus for signed and floating values |
| Predicates | Numeric comparisons, Boolean equality, !, short-circuit && and \|\| |
| Literals | Integer, floating and Boolean literals with type context from annotations, parameters, returns or concrete operands |
| Conversions | Float and Double construction from numeric values |

## Value types

- Structs have at least one stored property. Explicit requires field
  types. Fast and Compatible can infer numeric and Bool literal types.
  With no initializer in the struct body, the compiler synthesizes a
  memberwise initializer. Pass labels in declaration order. A stored
  `let` with a default takes no argument. A `var` with a default can
  be omitted, including between required arguments. A mutable optional
  without an initializer defaults to nil. An uninitialized optional
  `let` remains required.
  FTLS follows Swift 6.4 in both Swift 5 and Swift 6 language modes.
  A caller in another file can omit a private `var` with a stored
  default but cannot pass that field as an argument.
- Memberwise defaults support numeric and Bool literals, including
  payloads of optionals, and nil. The checker validates them in the
  declaring file and lowers them directly into the destination fields.
  Explicit initializers can assign fields, assign self or delegate to
  another initializer. An initializer declared in an extension preserves
  the synthesized memberwise initializer.
- Methods take a value receiver. Mutating methods also write back an updated
  receiver. Extensions, static functions, read-only computed properties
  (including static properties), getter subscripts, type aliases, Sendable
  markers and structural Equatable comparisons cover the math fixture.
- A separate index resolves overloads by owner, labels and concrete parameter
  types. It prefers fewer defaults and rejects unresolved ties. Binary
  operators can be overloaded. New infix symbols use default precedence.
  Parenthesize mixed expressions with custom operators. There is no global
  constraint search or user-defined precedence group support.
- SIMD2, SIMD3 and SIMD4 support scalar and vector construction, repeating
  values, contextual array literals, named components, checked dynamic indexing
  and lane-wise arithmetic. Integer vector addition, subtraction and multiplication
  use wrapping operators. Floating vectors also support sum. The optimizer combines
  independent groups of four Float operations into NEON or Wasm SIMD.
  Scalar lowering handles other lane types, unsupported patterns and
  unoptimized builds.
- Additional constructs include compound assignments, conditional expressions,
  guard with an exiting else, integer switch expressions with a default,
  switches on two to eight Boolean components with literal tuple patterns,
  floating squareRoot and isFinite, single-level
  optionals, nil, optional promotion, forced unwrap and lazy nil coalescing
  with a nonoptional fallback. Chained `??` associates to the right.
- Fast and Compatible infer a switch binding's result from the first
  arm. Swift 6.4.2 infers `Int?` for a combination of `Int` and `Int?`
  in either order. FTLS needs an explicit `Int?` annotation when the
  first arm produces `Int` and a later arm produces `Int?`.
- `for i in lower..<upper` accepts integer bounds of the same type.
  Both are evaluated once before binding the immutable loop variable.
  An inverted range traps. An empty range skips the body. Unlabeled
  `break` and `continue` target the nearest enclosing `while` or `for`.
  A range loop advances on both the ordinary back edge and `continue`.
  The checker conservatively rejects initialization of an uninitialized
  let inside a loop, including just before a break.
- Payload-free enums support nested declarations, simple cases, computed
  properties and exhaustive expression switches. FTLS represents cases as
  zero-based integer tags. String and CaseIterable markers are accepted on
  the fixture but raw values and allCases are unavailable.
- Flat tuples of 2 through 32 scalars support contextual construction and
  let destructuring in Fast. A typed let can be initialized on separate
  branches. Local functions can capture immutable locals, take unlabeled
  arguments and end with an explicit return. Their bodies are limited to
  bindings, assignment and the return, up to 512 lowered instructions.
  They cannot escape or recurse.

The index computes a fixed sequence of scalar lanes for each nominal value.
Fields use declaration order. SIMD3 has three lanes. Optionals carry a leading
presence flag. A projection refers to a range of locals and a value copy uses
independent storage. The limit is 128 lanes per struct and 32 nested layouts.
The internal calling convention flattens arguments. Wasm uses multiple results.
ARM64 callers pass an indirect result buffer in x8 when returning multiple
lanes, one eight-byte slot per lane. Non-leaf callees preserve that pointer.
Mutating methods return self before the declared result. Use scalar entry
points at ABI boundaries. Layouts and generated symbol names can change.

This subset has its own acceptance rules. The first error stops compilation.
The parser permits 64 terms in a flat chain and bounds recursive syntax
nesting at 40. Checkers also limit combined block and expression depth,
charging more for calls with aggregate argument checking. Unicode identifiers
follow XID with underscore, so emoji names are unsupported. Other unsupported
features include general imports, classes, nested tuples, unbounded arrays, strings, arbitrary
generics and protocols, closures, macros, async, arbitrary sequences, stored static
properties, property observers and general pattern matching. The compiler
does not implement Swift's complete initialization, exclusivity or access
control analysis.

### Borrowing a Swift protocol value on Linux ARM64

Interface 87 can export a public function that returns a synchronous
Bool requirement from one unlabeled `any P` parameter. The protocol
must be local to the native module, nonisolated and free of class
constraints. An individual class can conform. The body must be a
single getter read, optionally preceded by `return`. The input cannot
be copied, captured, returned or passed on. These readers stay out
of ordinary scalar overload resolution.

Interface 88 adds explicit `@MainActor` isolation to the reader.
The protocol can be plain or isolated. An isolated protocol requires
an isolated reader. The compiler checks this before lowering and
checks it again when consuming a serialized module. Stock clients see
`@_Concurrency.MainActor` on the exported function. The Swift symbol
and calling convention are unchanged. The caller must already be on
the main actor, so the synchronous read needs no executor hop. Other
isolated functions and general cross-actor calls remain unsupported.

The checked instruction carries the witness slot. The conformance
descriptor occupies slot zero. Each method or getter contributes one
slot, and a writable callback property contributes two more for its
setter and modify accessor. A protocol edit invalidates the cached
body even if the getter expression is unchanged.

Swift passes the opaque existential indirectly. Three buffer words
precede the dynamic type metadata and the witness table. The value
witness flags say whether to borrow the inline storage or project
the payload past an aligned heap header. This distinction depends on
alignment as well as size. The call preserves x20, uses it for Swift
self, passes the metadata and witness table in x0 and x1, and reads
the low bit of the result. Ownership stays with the caller.

Interface 89 distinguishes a class-bound protocol from an opaque
protocol with a class conformer. A local `P: AnyObject` passes the
object in x0 and the witness table in x1. The caller of the getter
borrows the object as Swift self in x20 and loads its dynamic metadata
from the object header into x0. The table remains in x1. There is no
inline buffer or box projection on this path. The symbol alone cannot
distinguish the layouts. The reader's recorded layout must match the
protocol constraint, including after an edit in another file.

### Protocol extension getters and forwarding on Linux ARM64

Interface 110 distinguishes a default getter from a nullary method
using its requirement kind. Interface 111 adds string dictionary
arguments and records the requirement indices of forwarding defaults.
An overload's name alone cannot identify its witness. The extension
and requirement must agree on argument labels, types and result.

The supported forwarder is a synchronous, nonthrowing return of
a same-name overload on the same receiver. It passes a nonempty,
unchanged prefix of its arguments. Only Bool, Int, String and
`[String: String]` inputs fit this path, in at most six general
purpose registers. Results can be Bool, Int or Int32. Class-bound
protocols require a different calling convention.

The generated tail call preserves borrowed Self in x20. It moves
metadata and the witness table toward x0 in that order so a shift
of one register preserves both values. The table starts with a
conformance descriptor. Each preceding requirement contributes one
slot, plus two more for a writable callback's setter and modify
accessor. A branch through the selected slot returns directly to
the caller. No argument is copied into owned storage.

### Namespace constants and string dictionaries on Linux ARM64

Interface 118 adds public static `[String]` constants on caseless enums
and nonoptional `[String: String]` arguments and results on free functions
and namespace methods. These require FTLSRuntime. Parameters borrow a
single reference, and the result transfers one owned reference to the
caller. Dictionary lookup returns a presence bit and a String so an
empty value stays distinct from a missing key.

An array initializer must contain only string literals. An empty array
needs an explicit type. The addressor publishes stable storage through
`swift_once`. The getter reads that storage and retains the array. Calls
from another primary resolve to the same getter as calls in the defining
file. The initializer is hidden in the defining object.

### Two Boolean fields on Linux ARM64

Interface 90 describes a top-level Equatable struct with two public
Bool fields and a public initializer with matching labels in field
order. It preserves which arguments have literal defaults and the
value of each default. The record can also conform to Sendable.
Hashing, coding and optional fields need other layouts or witnesses.

Each field occupies one byte, with size and stride two and alignment
one for the pair. The Swift initializer takes two Boolean arguments
and returns one 16-bit value. Internally FTLS keeps two scalar lanes.
The public wrapper places the low bit of each lane at bit 0 or 8.
Concrete equality receives packed values. The Equatable witness reads
two bytes from each address. The first byte supplies 254 spare values,
starting at 2, so a generic optional check never reads the second byte
of a nil value.

A public static let may call the same record's initializer with Boolean
literals or omitted literal defaults. The initializer must only assign
parameters to fields. The call checker validates argument binding.
The static addressor uses Swift's once token to publish two bytes at
a stable address. The getter loads the same halfword. The generated
interface exposes a read-only static property.

### Flags after an optional Double on Linux ARM64

Interface 91 adds a direct Equatable record layout. It begins with
a Bool, optionally followed by one Int, then a Double? and one to
three Bool fields. The initializer uses field order and matching
labels. It can default a Bool to a literal, an Int to zero and a
Double? to nil. The supported computed properties return Bool or
String?. Codable and Hashable need separate witnesses.

Swift passes each initializer argument separately. For a receiver
or a return value, the optional's nil discriminator and the trailing
flags occupy successive bytes of a single register. FTLS passes an
explicit presence bit, a floating-point payload and independent flag
lanes. The wrappers convert the payload bits between an integer
register and d0 and invert the discriminator. A returned optional
String uses the existing three private lanes and two Swift words.

The first Bool supplies 254 spare values. A trailing field may start
immediately after the optional tag, even though the record's stride
rounds up to eight-byte alignment. The equality witness uses the
stored byte offsets, skips padding and ignores the payload of nil.
For a present Double, opposite signs of zero compare equal and NaN
compares unequal to itself.

### String helpers on Linux ARM64 records

Interface 92 records the argument labels and result type of a public
static method taking one or two Strings and returning String or Bool.
These methods use Swift's argument and result registers directly. The
symbol includes the struct context and the static method suffix. The
interface preserves each external label, including an unlabeled
argument. Private helpers stay inside the implementation.

An instance getter returning String can also borrow an indirect
record with a compact field layout containing Strings, Bools, Ints
and optional Doubles. The wrapper reads the receiver through Swift's
context register. It expands each optional Double into a presence
flag and a floating-point argument before calling the body. The two
words of the returned String already occupy Swift's result registers.

For `text.unicodeScalars.allSatisfy { … }`, the compiler evaluates
the String once and uses the owned scalar array from scalar iteration.
The predicate sees one Unicode scalar at a time in source order.
An empty input returns true. The first false result exits the loop
without evaluating the predicate for any subsequent scalar.

### Optional String fields on Linux ARM64

Interface 93 covers indirect, top-level Codable and Equatable records
whose reference fields are all optional Strings. The other stored
fields can be Bool or Int. The initializer takes the fields in order.

An optional String uses zero in its second word to encode nil. A
record with all its Strings nil is still a valid value. To distinguish
that value from an absent record, the value witnesses use the spare
values 1 through 4095 in the first optional String's object word.
For a pair of optional Strings followed by a Bool, that word is at
byte 8. A leading Int moves it to byte 16. If the record also has a
required String, its object word has one more spare value and takes
priority regardless of declaration order.

The Swift wrapper for a failable conversion from a payload enum
writes zero on failure. FTLS therefore rejects that public initializer
for this layout. An internal conversion remains callable within FTLS.
The driver reports the missing entry point for stock Swift callers.

### Borrowing wide records on Linux ARM64

Interface 94 permits a getter that returns a payload enum to borrow
a record containing embedded fields beyond the former limit of 248
internal words. The record limit remains 500. Converting initializers
still use the old limit because they also own the incoming enum.

Swift passes the receiver by address in x20. Before calling the FTLS
body, the wrapper expands the receiver into the stack space reserved
for outgoing arguments and the enum result. It then reads the words
in order. The first eight integer arguments and first eight floating
arguments go into separate register banks. Each spill writes to a
slot at or below the word just read. The wrapper checks that the
store stays below the result area and never overwrites unread data.
The caller retains ownership of the receiver throughout the call.

The load and store instructions address one 64-bit register at a
time. Their unsigned 12-bit immediate counts eight-byte words, so the
largest offset is 32,760 bytes. The encoder places the word index in
bits 10 through 21. Stack adjustment uses a separate 12-bit immediate
in bytes. Keeping the frame aligned to 16 bytes limits it to 510 words
(4,080 bytes), well within range of each load and store.

### Bounded arrays in standalone functions

Standalone ARM64 and Wasm code accepts `[Int]`, arrays of plain
records with one to eight scalar fields and arrays of flat tuples
with two to eight scalar components. A declaration such as
`var free: [(Int, Int)] = []` supplies the expected type for
`free.append((row, col))`. Tuple components support numeric and
named projections. An empty literal needs a type.
Supported operations include `count`, `isEmpty`, `append`, indexed
reads, element replacement and direct writes to mutable element fields.
Bindings, parameters and return values have independent value semantics.

The three searches stop at the first match. `first(where:)` returns
an independent optional element, `firstIndex(where:)` an optional Int
and `contains(where:)` a Bool. Missing matches yield nil or false.
An optional record supports a projection such as
`rows.first { !$0.merging && $0.id == key }?.value ?? 0`.
`filter` and
`removeAll(where:)` visit elements from the start and preserve the
order of survivors. Each predicate takes one element and returns
Bool. It may be a single expression with a named, shorthand or ignored
parameter, or a directly referenced local helper. The compiler emits
one loop and no escaping closure object. Filtering builds a fresh
array. Removal copies the survivors back after the last decision.

A nonrecursive local helper reads current scalar bindings, can update
captured scalar variables and may read a captured array. Its body is
limited to 512 IR instructions and has a single result path in this
subset. An in-range literal subscript checks the live count before
reading the known slot. A predicate cannot mutate its input. Removal
also rejects reads of that array during the predicate, including
through a local helper. Stored closures and escaping parameters are
unsupported.

Each array has room for 32 elements. A longer literal is a compile
error. Appending to a full array traps. Stock Swift can continue growing.
A negative index or an index at or above the current count traps before
a result is returned. Access uses bounded branches over scalar locals.

The representation uses one Int count and 32 copies of the element
layout, including unused slots. An Int array takes 33 lanes, 132 bytes
of Wasm values or 264 bytes of ARM64 slots. The largest record array
uses 257 lanes, at most 2,056 bytes per materialized value counting
eight bytes per lane. Copies and temporaries each use their own slots.
These are representation bounds. Actual stack usage also depends on
the backend and call depth. The array needs no heap or Wasm linear
memory. The checker limits a function to 40,000 scalar locals and
500,000 instructions, with up to 512 argument and 512 result lanes.

Keep public interfaces scalar. This layout uses FTLS's private calling
convention. Native modules keep their existing Swift runtime arrays.
Snapshot state keeps its separate bank and validation rules.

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
3. **Index.** Ordered signatures define call indices. A duplicate signature or
   unsupported type fails before body emission. The index permits mutual
   recursion across files without reparsing.
4. **Check and lower.** A noncopyable Checker tracks typed local slots and
   lexical scopes per scalar function. Modules using value features or
   overloads use ValueChecker. Both paths produce typed stack IR. A
   local pass folds wrapping integer literals and removes integer identities
   without removing potentially trapping operands. Logical operators lower
   to result-bearing conditional blocks. For value modules the optimizer
   retains up to 32,768 instructions of straight-line leaf bodies for
   inlining at later calls. It removes redundant copies, checks the lifetime
   of each borrowed snapshot against intervening writes and control flow,
   then packs independent Float operations. ARM64 reserves v25 through
   v31 for packed results after the final call and hoists invariant inputs
   into unused argument registers in eligible loops. Wasm uses v128 locals.
   All other IR storage dies after each body.
5. **Encode.** Noncopyable byte buffers emit the Wasm header, deduplicated
   function types, function indices, named exports and length-prefixed code.
   Signed LEB128 carries integer immediates. Float bits are little endian.
   Two inline scratch-slot entries cover 32- and 64-bit overflow checks.
6. **Reuse.** A session caches parsed files and encoded scalar bodies.
   It reparses each edited file and refreshes every local syntax ID in the
   scalar index. If the target and file list are stable and ordered names
   (including UTF-8 spelling) and signatures still match in every edited file,
   it skips indexing the other files and retains the Wasm header. Otherwise
   it rebuilds the full index. A change of target or symbol table
   invalidates all bodies because calls contain numeric indices. Otherwise,
   exact UTF-8 comparisons from each function name through its closing brace
   permit reuse inside a changed file. Unchanged files reuse one contiguous
   buffer. Native code keeps relocations relative to each function. The
   scalar object writer can patch Mach-O and ELF text directly when all
   sizes and relocations remain identical under a refreshed index.
   Changes to a call target, call offset or function size rebuild the
   whole object. The returned byte arrays preserve earlier snapshots by
   copy-on-write. Parser plug-ins can leave
   Function.endOffset at zero to opt out of reuse within edited files.
   All modules cache the last complete artifact until the first edit,
   target change or product change. Value modules compare UTF-8 outside all function bodies, file order and imported math
   symbols. Any change to these invalidates all bodies, including field
   reordering, enum tag changes and edits to default arguments. For body
   edits, the session tracks calls to earlier functions before inlining.
   Rechecking an earlier function also rechecks its potential inline users,
   transitively. Replaying the bounded leaf table keeps optimized output
   identical to a clean build. Reuse stops where a changed instruction
   budget could affect eligibility. Only successful value builds replace
   the snapshot. One-shot compilation skips the persistent body cache.

## Concurrency

The asynchronous compiler partitions source files and then scalar function
indices into contiguous ranges. Each task owns its output buffer and reads
the immutable index. Joining in source order keeps diagnostics, function
indices and object relocations deterministic. Value module checking remains
serial so inlining sees the same earlier functions. The `parallelBodyWallNS`
metric measures elapsed time for the parallel phase. Checking and encoding
metrics include the sum of worker durations and may exceed wall time.

## Wasm contract

The scalar frontend supports `import Foundation`. This enables
a small set of Float math operations within the file. Each referenced
sin, cos, asin, acos or atan2 requires its Float implementation from the
host. Wasm uses the env namespace with sinf, cosf, asinf, acosf and atan2f.
Native objects refer to these symbols through relocations. Link with libm.
This feature does not load Foundation or its module metadata.

Other scalar output is import-free. A scalar module needs no start
function, memory or WASI. For Shaker's opt-in SwiftUI path, the
[view adapter](../Tools/BrowserWorker/README.md#a-swiftui-screen)
uses a separate host prelinked against the SDK. The host supplies the
Isomer reactor entry points and owns the screen state. The Worker
compiles each edit into a guest that calls the host.

Scalar functions exchange raw values. Pass canonical sign- or
zero-extended i32 inputs for narrow integers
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

## Swift caller experiment

[SwiftCaller.swift](../Tests/ABI/SwiftCaller.swift) links Swift-compiled
calls directly to FTLS-generated code. The declarations use explicit
linkage names through the underscored `@_silgen_name` attribute and pass
integers, Float and Double in registers, plus a ninth integer on the
stack. The harness covers mixed arguments, recursion and a call across
functions. It also compiles the scalar fixture with stock Swift to check
ordered and unordered comparisons and leaf register allocation limits.
This establishes a small overlap with the native Swift calling convention.
It does not cover Swift mangling, aggregate passing, error results, type
metadata, resilience, reference counting or witness tables.

## Next steps

- Extend native/reference parser coverage with each language feature.
- Explore smaller invalidation units and parallel file checking for large
  Isomer builds. Keep Explicit predictable. Expand Compatible beyond concrete overloads.
- Expand the scalar interface toward Swift calling conventions and data
  layout, testing against official Swift before mixed-toolchain targets.
- Extend coverage to more of ThreeCore. Add modules, ownership, ARC, generics and protocols for
  ThreeCore and Isomer. Measure startup and peak memory in Shaker.
- Extend Shaker's prelinked SwiftUI host to cover more SDK calls.
  Add Bazel toolchain selection and self-hosting stages as the compiler and
  its parser dependencies enter the supported subset.
