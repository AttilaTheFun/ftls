# FTV3 shared screen contract, revisions 3.0 through 3.6

The FTLS compiler and Shaker verifier share these wire assignments.
An assignment reserves a number. Enable an operation only after both ends
implement it. Reject unsupported records even if their lengths are valid.
Keep `sharedView:true` on FTV2. The separate Worker request is
`sharedView:3`. There is no automatic downgrade.

Use the same minor version in FTS3 and every resulting FTV3 frame.
Use the highest minor version required by the screen. The additions listed
under minor 6 require 3.6. Literal collection replacements require at
least minor 5. A full-viewport
GeometryReader requires minor 4, size state or offsets require minor 3,
and record vectors require minor 2. Use minor 1 for a 3.1 operation
and minor 0 for all other plans.
A 3.1 operation in either conditional arm requires at least minor 1 for the
entire module, even on frames where that arm is empty. An unused
extension does not change the version. Reject newer minor versions,
mismatched headers and operations newer than the declared version.

## Compiler coverage

An optional `@main` App may precede the screen declarations or follow
them at the end of the file. Its WindowGroup must construct the root
View without arguments. Moving the App between these positions keeps
the same Wasm bytes and requires no change to the host.

For a resolved package, create a `WasmPackageSession` with a
`.snapshotView` product. The root target must contain an `@main` App.
It may precede or follow the screen or live in a separate file.
A package screen may have no state. Its schema then has zero slots.
Each file can end in one `#Preview` with an optional plain name.
It may also appear in its own file. It must construct a local view
without arguments, optionally inside a `NavigationStack`. Only the
App's WindowGroup selects the displayed screen. FTLS checks a
preview-only view without adding its records or actions to the
window. Traits, multiple expressions and macro expansion are
unsupported. See the [package rules](../README.md) for the
conditions that can exclude a companion file.

The screen can import a direct library dependency and call a public
unary helper in a scalar button action,
such as `count = nextCount(count)`. An import in the App file has no
effect on the screen. Each library has its own type checker. All
linked helpers must fit `() -> i32` or `(i32) -> i32` after lowering.
They share the action's fuel counter. The linked guest still has no
imports and at most 256 functions.

Use `Compiler.snapshotView(configuration: .init(wasmFuel: 512))` in
Swift. The compiler checks a single screen with 1...32 state properties
(Int, Bool, Bool?, a named optional enum, CGSize, one Set<Int> or one
bounded record vector). Only a full-viewport
GeometryReader requests inputs. A condition reads one Bool property
or field, optionally negated, or tests an optional or set as described
under minor 6.
The guest computes current interpolated Int values and selects
conditional string literals. Frame dimensions can read the viewport.
Colors select among validated constant channels. The first emitter checks the
total size of both arms against the output limits. It assigns IDs by
lexical sibling position within each parent and gives each conditional
arm a separate range. Structural edits can change these IDs. State
migration uses property names independently of view identity.

A button can change several properties. Each Int or Bool assignment
can read its own latest value and literals. Repeated assignments run
in source order, including inside called methods. An intermediate
overflow traps even if a later assignment would overwrite the result.
Only the last value reaches the candidate bank. The action returns
one mask bit per affected slot, even when its final value equals its
initial value. Repeated scalar writes need no new wire operation.
Record vectors also support repeated writes, as described below.
Other state types allow one assignment per action.

A screen may have up to 128 assignments across all its buttons. Plan
and action calls refill their fuel budget on entry. Nil selects a
default budget of 1,000,000. A call needs one unit plus one per
assignment and the row costs below. General cross-slot expressions
and animation events remain future extensions.

The view parser retains single named parameters and complete blocks
for chained trailing closures on members. This covers the syntax of
`.onChanged { sample in … }` followed by `.onEnded { sample in … }`.
Member callbacks with an explicit argument list, such as
`.onChange(of: count) { next in … }`, retain their arguments too.
Until event dispatch is supported, view lowering refuses the first
named member callback at its name and produces no guest. A parameterless
`.onTapGesture` or `.onAppear` and a gesture using `$0.translation` also
fail compilation. Keep the previous screen active on failure. Do not
dispatch reserved input kinds.

### Typed helper calls

The screen can declare computed properties and methods returning
`some View`. Put child `struct …: View` declarations after the screen.
Each child needs explicit stored input types followed by a single
`body`. A helper returns one view, implicitly or with `return`.
Use at most 64 distinct helper names and 32 inputs per declaration.
Keep buttons on the root screen. Overloading, recursion, unused
helpers and additional state owners are unsupported.

A root button action can call a screen method such as `reset()`
with no parameters and an omitted or explicit `Void` result. These
methods can call one another directly. The compiler expands calls
in statement order and checks the combined action, including the
limits on total writes and repeated assignments. Each screen permits
1024 action calls across all expanded buttons, with at most 32
active methods.
There are no extra exports or host callbacks. Passing arguments,
returning early and calling an action while rendering are unsupported.

A trap or fuel exhaustion in a called method rejects the entire action.
Discard its private copy. In 3.0–3.2 an earlier assignment can already
have reached a candidate cell. From 3.3 even the candidates remain
unchanged on a trap. The installed state stays intact in every version.

A screen allows 32 active helper expansions and 1024 calls in total,
including methods that return dimensions. Expanded views also count
toward the ordinary builder depth, operation and output limits.

The compiler binds arguments in declaration order at each call site.
Method parameters support separate argument labels and local names.
A screen helper can read screen state. A child can only read its
inputs. Pass a current ForEach record to a method to project its Int
and Bool fields there. The following inputs are supported.

| Type | Sources and uses |
| --- | --- |
| String | Plain literal or forwarded input. `Text(title)` emits verbatim text |
| Int | Literal, state, row field or forwarded input for interpolation or color selection |
| Bool | Literal, state, row field or forwarded input for conditions |
| CGFloat | Literal, viewport dimension, computed or forwarded input for a frame or offset |
| CGFloat? | A dimension or nil, resolved with a frame fallback such as `width ?? size` |

Numeric, Bool and nil defaults follow the ordinary stored-field rules.
The guest reads live state, viewport inputs and row fields on each
redraw. Helper calls produce the same records as their expanded
view trees. Repeated uses have distinct sibling positions and keep
row keys. No new import, input ID, state descriptor, record type or
minimum minor is required for composition.

### Computed layout

A screen may declare literal constants such as `private let gap: CGFloat = 8`.
Use up to 64 stored dimensions and colors in total. A full-viewport
GeometryReader or helper can have up to 32 layout statements before
its result. Use distinct names. An inferred binding must have a dimension
input or an explicit `CGFloat` conversion. Annotate a literal-only
binding to keep its type unambiguous.

```swift
GeometryReader { geometry in
    let side = max(200, min(geometry.size.width - 32, geometry.size.height - 120))
    let cell = (side - gap * 5) / 4
    Rectangle().fill(Color.white)
        .frame(width: cell, height: cell)
        .offset(x: gap + cell, y: -cell / 2)
}
```

A screen method returning `CGFloat` can supply a whole dimension
for a binding, frame, offset or helper argument. Bind the result to a
local before using it in arithmetic. For example, with `gap` as above
and `index` an Int state slot, use `.offset(x: origin(index, cell),
y: origin(3, cell))` in the reader.

```swift
private func origin(_ index: Int, _ tileSize: CGFloat) -> CGFloat {
    gap + CGFloat(index) * (tileSize + gap)
}
```

Each call binds its own arguments. The method can read stored screen
values. Pass reader dimensions and caller locals explicitly. Use
`return` after any local bindings in a scalar method.

Frame dimensions, offsets and helper inputs support binary64 arithmetic
with `+`, `-`, `*`, `/`, unary minus, two-argument `min` and `max`, and
`abs`. Convert a named Int state or scalar helper input with
`CGFloat(count)`. A ForEach body can pass Int fields to a scalar
method, as in `origin(tile.col, cell)`, or convert them directly with
`CGFloat(tile.row)`. Bool and optional fields are invalid dimensions.
In screen methods with an explicit `return`, local dimensions may use
`var`, `=`, `+=` and `-=`. Each assignment computes a new value and
preserves any earlier copies. Parameters, stored values and row fields
are read-only. The reader and computed view properties still require
immutable bindings.

A method can switch on an optional enum field of its current row.
Use one unqualified enum case per arm, cover every case and include
`nil`. Arms can update local dimensions or use `break`. For example,
if `entry` has cases `.left` and `.right`, the method can adjust a
position before returning the view.

```swift
var x = origin(tile.col, cell)
switch tile.entry {
case .left: x += cell + gap
case .right: x -= cell + gap
case nil: break
}
return Rectangle().fill(Color.white).offset(x: x, y: 0)
```

A method with an explicit return can nest layout conditions up to eight
levels deep. Use Bool state, Bool row fields, membership of an Int row
field in a stored set, and `!`, `&&` or `||`. A single `if let` can
unwrap optional enum state. Switch on the bound name inside that arm
and cover the enum cases without a nil arm. For example, the host can
supply a signed translation and the IDs of affected tiles.

```swift
if movingIDs.contains(tile.id) || tile.merging {
    x += dragOffset.width
    y += dragOffset.height
}
```

Only the selected arm updates local dimensions. A skipped arm keeps
the incoming values. Names declared inside an arm stay there. Each
block accepts up to 32 statements within the shared layout budget.

The guest loads outer dimensions once per redraw. Each loop reads
validated fields and caches any requested membership results for
the current row, even if a conditional skips their use. Each search
examines at most 32 members. Conditions and geometry run in Wasm
locals. An empty collection skips these calculations. All loops and outer
dimensions share the same limits of 256 syntax nodes per calculation,
1024 total locals including seven reserved for rendering, and 4096
typed instructions for layout.

Only a displayed record checks the resulting value. A nonfinite value,
a magnitude over 65536, or a negative frame dimension traps the plan.
Negative offsets are valid. Discard partial output on a trap and retain
the last validated view. Layout never writes to either state bank.
The existing viewport descriptors, frame and offset records still apply.

## Guest and host

Require Wasm32, zero imports, no table, no start, one unshared memory
with minimum and maximum one page, and exactly these exports.

| Export | Type | Meaning |
| --- | --- | --- |
| memory | memory 0 | Fixed 65,536 bytes |
| ftls_plan3 | () → i32 | Snapshot length in bytes at address 16384 |
| ftls_action3_N | () → i32 | Bit mask of proposed slot replacements |

N is a canonical decimal index from zero to action count minus one.
Validate sections, types, memory limits, code and data budgets before
instantiation. Reject unexpected exports. Allow one active segment
at address zero containing the schema. Constant bytes for a snapshot
may occupy a second active segment at 16384. No other segments, shared
memory, imported services or host pointers. Limit the guest to 1 MiB
and 256 functions. A metered guest refills its budget on each exported
call. Apply independent deadlines and call limits in an isolated runner.

Memory addresses are absolute. Header offsets are relative to the header. All numbers are little-endian. Read
unaligned fields by value. All spans are half-open. Never interpret
Wasm memory as a Swift struct. Snapshot and schema lengths include headers.

| Address range | Content |
| --- | --- |
| 0..<8192 | Immutable schema, exact first segment length |
| 8192..<8448 | Current state, 32 cells |
| 8448..<8704 | Candidate state, 32 cells |
| 8704..<9216 | Inputs, 64 cells |
| 9216..<11264 | Current rows if present, otherwise zero |
| 11264..<11520 | Current heights from 3.3, otherwise zero |
| 11520..<11776 | Current set members from 3.6, otherwise zero |
| 11776..<12800 | Reserved, zero |
| 12800..<14848 | Candidate rows if present, otherwise zero |
| 14848..<15104 | Candidate heights from 3.3, otherwise zero |
| 15104..<15360 | Candidate set members from 3.6, otherwise zero |
| 15360..<16384 | Reserved, zero |
| 16384..<65536 | Snapshot, maximum 49,152 bytes |

Copy and validate the schema before calling any export. Keep an owned
copy. The host owns state, input values, the installed tree and the
generation number. Before every call supply current state, initialize
candidate state from current state and populate inputs. Zero unused cells.
A plan may write only to its returned span. An action may write only to
cells in its returned mask and the associated candidate spans
for selected vectors from 3.5 or sets and sizes from 3.6. Keep the schema and all bytes outside
these authorized spans unchanged. Discard the
instance on any failure. A fresh instance hydrated from host state must
produce the same result for the same inputs. Never rely on guest globals
to retain application state.

## Schema at zero

The first 16 bytes are the following fields in order.

| Offset | Type | Content |
| --- | --- | --- |
| 0 | 4 bytes | ASCII FTS3 |
| 4 | u16 | Minor version, 0 through 6 |
| 6 | u16 | Total schema bytes, 17...8192 |
| 8 | u8 | State count S, 0...32 |
| 9 | u8 | Input count I, 0...64 |
| 10 | u8 | Action count A, 0...64 |
| 11 | u8 | Screen name byte count, 1...128 |
| 12 | u32 | Reserved, zero |

Follow the header with the screen type name, S state descriptors, I
input descriptors and A action descriptors in that order, without padding.
Require exact consumption. Names use the ASCII identifier subset [A-Za-z_][A-Za-z0-9_]* of
1...128 bytes, without NUL. Compare the exact encoded names. Reject
duplicates. The order defines the zero-based cells and action indices.

* State descriptor — type u8, name length u8, reserved u16 zero,
  initial cell u64, then the property name. Types 1 and 2 mean Int and
  Bool. Reserve 3 for binary64, 4 for optional Int and 6 for point.
  Minor 6 assigns 5 for optional Bool, 8 for a bounded set and 9 for
  an optional enum. Type 7 is a bounded record vector.
  Type 10 is CGSize, available starting in 3.3.
  State in 3.0 and 3.1 only allows types 1 and 2. Type 3 is available for inputs.
* Input descriptor — stable input ID u32, type u8, three zero bytes.
  The ID determines meaning across recompiles. The cell index can change.
  IDs 1 and 2 are viewport width and height, 3 is display scale, 4...7
  are safe insets top, leading, bottom and trailing, 8 is elapsed seconds,
  9 and 10 are drag translation x and y. All ten require type 3, a finite
  binary64. Reserve 11...15 for gesture phase, sequence and velocity,
  16...31 for animation and lifecycle, 32...47 for keyboard and focus,
  48...63 for accessibility and environment, 64...127 for host services.
  ID zero and unassigned IDs are invalid. Reject unavailable inputs.
* Action descriptor — stable nonzero action ID u32, allowed write mask
  u32, event kind u8, seven zero bytes. Require unique action IDs, no bits for
  undeclared slots and an exact export for every action. Kind 1 is tap.
  Reserve 2 for appear, 3...5 for drag begin/change/end, 6 for timer and
  7 for toolbar. Never dispatch an action without a matching active
  binding and generation. Index N selects the export. The ID identifies
  the action across recompiles. It is independent of slot and node IDs.

Int occupies the low 32 bits of a cell as a two's complement wasm32 value.
The high 32 bits must be zero, including for negative values. Bool is a
whole cell equal to 0 or 1. Other patterns are invalid. Host geometry and
gesture values must be finite and within host limits. Reject missing and
duplicate inputs. The guest computes expressions from this fixed snapshot.

### Minor 2 record vectors

Minor 2 has exactly one type 7 slot. Minors 3, 4 and 6 permit zero or one.
Minor 5 requires one. A 3.6 guest can use both a vector and a set.
The vector name, cell and ordinal follow the existing state rules. Its schema initializer is zero. A live cell
holds the row count as a u64, 0...32. No other descriptors change.

Immediately after that property's name and before the next descriptor
read these packed bytes, in order.

* Four u8 values give the record name length, field count (1...8),
  key field index (zero based), and capacity (exactly 32).
* The record type name follows, then the field descriptors in order.
* Each field begins with four u8 values giving the field type, field
  name length, enum name length and enum case count. Read the field
  name. Types 1 and 2 mean Int and Bool with both enum bytes zero.
  Type 9 means optional tag-only enum. Read its type name, then
  1...32 case names, each prefixed by a u8 byte length. The enum cell
  is u64 zero for nil or 1...case count in declaration order.
* Use the same identifier validation and exact byte comparisons as in
  minor 0. Reject repeated field or case names and inconsistent layouts
  for repeated enum types. The key must be an Int named id.
  Keep the total schema under the existing 8192-byte limit.

Use 9216..<11264 for the current rows and 12800..<14848 for the
candidate rows. Row i starts at bank base + 64 * i. Each field occupies
one 8-byte cell in declaration order with the standard scalar encoding.
Encode a signed wasm32 Int as its low 32 two's complement bits and
four zero bytes above them. For example, -1 is ff ff ff ff 00 00 00 00.
Encode Bool as u64 0 or 1. Compare keys by equality of the exact low
32 bits after checking all upper bits are zero. Zero every unused byte,
including unused fields and rows. Minor 2 reserves the following
1536 bytes in each bank as zero. From 3.3 use the first 256 bytes
of each tail for heights as described below. Require distinct keys
across the entire live vector, even for hidden rows. Check the count before computing any offsets.

Collections are read-only in minors 2 through 4. The host supplies both banks
on every call. The plan emits ordinary records for the active rows.
No layout, filtering or iteration bytecode runs on the host.
Each node in a row subtree keeps its ID through reordering and
value edits as long as the row key stays the same. Validate IDs as
opaque nonzero u64 values and reject duplicates as before.

Before 3.5 reject type 7 writes, including the slot bit in an action mask.
On reload preserve the named vector only for a byte-identical record
descriptor. Reject a changed layout for the same property. Publish a
new version only after all state and its first redraw validate.

The compiler accepts one Identifiable record and optionally one enum
with a single list of payload-free cases. Declare an immutable Int id,
Int or Bool fields, Bool fields initialized to false and optional enum
fields initialized to nil. Use an explicitly typed empty array as the
initial state. In a stack, use `ForEach(items) { item in ... }`.
Use Int fields in Text and in [computed layout](#computed-layout).
Select a branch using a Bool field.
Optional enum fields support exhaustive layout switches as described
above. Nested loops, modifiers on the loop itself, per-row actions and
other enum expressions remain unsupported.

An adjacent pair of filtered loops can divide the same array by a
Bool field and its negation. Use the same element name and identical
body syntax in both loops. Either predicate can come first.

```swift
ForEach(rows.filter { $0.active }) { row in Text("\(row.id)") }
ForEach(rows.filter { !$0.active }) { row in Text("\(row.id)") }
```

The guest validates every key and field before either scan, including
duplicates across the two groups. Each pass visits the original bank
in order. Only matching rows execute the layout and emit records.
Both passes use one compiled body and one ID prefix per node, so a
key and all its descendants keep their IDs when the field changes.
Another pair gets distinct prefixes. A lone filter, other predicates,
intervening views and differing bodies are refused.

Charge one unit of fuel per visited row per scan, even for a skipped
row. Count a pair as one loop for the output budget because each
validated row appears exactly once.

A read-only search can run outside ForEach. An Int method called from
Text interpolation may return the first matching row's Int field with
a literal fallback. A condition may test membership with a predicate.

```swift
private func value(at row: Int, _ col: Int) -> Int {
    tiles.first { !$0.merging && $0.row == row && $0.col == col }?.value ?? 0
}

// In a stack
Text("Value \(value(at: selected, 2))")
if tiles.contains(where: { $0.value >= 2048 }) { Text("Won") }
```

Predicates can use Int and Bool row fields, Int arguments or state,
literals, comparisons, negation and short-circuit Boolean operators.
Use one expression and a named parameter or shorthand. Each search
reads the validated current bank in storage order. Charge one fuel
unit per row visited and stop at the first match. A skipped arm costs
no search fuel. Save the result in a guest local so the two branch
markers agree without scanning twice. The host receives a normal
integer or condition. No extra opcode, state slot or minor is needed.
A missing match gives the fallback or false. Search inside another
row loop and mutation inside predicates are unsupported.

The compiler also accepts a nonempty half-open range of 1–32 literal
signed Int keys, independent of the record array. It expands the body
at compile time. Every copy counts against the fixed byte, record and
layout budgets. A range adds no new operations or minimum minor.
Reserve one sibling position for the whole loop. Within that site,
derive the child positions from the 32-bit key and the ordinal in the
body. Changing the endpoints preserves the IDs of overlapping keys
and following siblings if the body and parent structure are unchanged.

```swift
ForEach(0..<16, id: \.self) { index in
    Rectangle().fill(Color.white)
        .offset(x: origin(index % 4), y: origin(index / 4))
}
```

An Int helper argument can take the remainder or quotient of a bound
constant Int and a literal. Division truncates toward zero. A zero
divisor or Int32.min with −1 is refused. Nested loops and buttons in
the body are unsupported for both loop forms.

Budget one copy of each record array loop body at compile time. Count all static
records and both conditional arms, even when only one arm renders.
For each byte or record budget B, with fixed cost F and combined cost
R per row, the safe count is floor((B − F) / R) when R is positive.
Use the smallest of those bounds and 32. Check the full count cell,
all live field values and distinct keys before the first snapshot write.
Trap on failure. Never truncate. The host must independently check
all banks and frame limits, including zero padding. Meter one unit
per validated row and one per rendered iteration in addition to the
entry cost. Each row compares its key to at most 31 earlier keys.

### Guest function types by minor version

| Minor | Allowed function types |
| --- | --- |
| 0, 1, 2 | `() → i32`, `(i32) → i32` |
| 3, 4, 5, 6 | The same two types plus `() → ()` |

The emitter declares the signatures in table order. Plan and action
exports always use the first type. Typed scalar mutations are private
and use the second type. Starting in 3.3 exactly one private validation
function uses the third type. It has no arguments and **no result**.
It is never exported. The emitter places it last and calls it before
plan or action stores. From minor 4, a GeometryReader also checks the viewport in that same
function. Refuse unexpected signatures, extra exports and any attempt
to export the private validator.

### Minor 3 size state and offsets

Use state type 10 for CGSize. Its initial cell must be eight zero
bytes, representing `CGSize.zero`. Each size occupies one named slot.
For slot i, read the current width at 8192 + 8i and height at
11264 + 8i. Candidate width and height are at 8448 + 8i and
14848 + 8i. Store both as little-endian binary64, finite and in
−65536...65536, including fractional and negative drag distances.
Preserve both components together by name and type when slots move.

Both height arrays have **32 cells**. Require eight zero bytes for
each non-size slot and for **every index at or beyond the state count**
in both arrays. Through 3.5 keep 11520..<12800 and 15104..<16384 zero. If no
record vector is declared, keep both 2048-byte row regions zero too.
For earlier minor versions the entire original tails remain zero.

Sizes remain read-only from 3.3 through 3.5. In these versions reject size bits in action masks and
any change to a size component. Validate both banks before use.
Run actions and the proposed redraw on private copies. A rejected
action, including a trap or a failed redraw, leaves **both installed
banks unchanged**, including size heights and record rows. Discard
the private copies on failure.

Operation 38 applies an offset to the most recently completed view.
Repeat its ID. Require exactly two signed binary64 arguments in x, y
order with the same bounds as the size components and empty text.
The guest resolves the coordinates. The host applies the visual
translation without changing the space reserved by layout.

Reject every NaN (either sign, quiet or signaling), positive and
negative infinity, and magnitudes above 65536. Never clamp, substitute
zero or publish a partial result. Validate the two offset arguments
even if the state is valid. For a refusal test, place one of the
following bit patterns in both copies of a component or in either
offset argument. Each row must be refused independently.

| Value | Little-endian bytes |
| --- | --- |
| Quiet NaN | `01 00 00 00 00 00 f8 7f` |
| Positive infinity | `00 00 00 00 00 00 f0 7f` |
| Negative infinity | `00 00 00 00 00 00 f0 ff` |

The compiler accepts `CGSize.zero` or a typed `CGSize` property with
`.zero`. Supply both offset arguments as signed literals, size components
or [computed dimensions](#computed-layout). A size component used as
a frame dimension must be nonnegative. A plan or action checks the two
banks' size components for bitwise equality and valid values, including
the zero padding in both height arrays, before any store. From minor 3
the guest also computes every proposed scalar replacement before it
writes any of them. For the first writable size version see minor 6. Always validate independently on the host.

For example, let `dragOffset` be slot 1 after an Int property.

```swift
@State private var dragOffset = CGSize.zero

// Inside the view body
Rectangle().fill(Color.white)
    .offset(x: dragOffset.width, y: dragOffset.height)
```

For a drag to (−12.75, 6.125), supply −12.75 at 8200 and 8456,
and 6.125 at 11272 and 14856. The shape, fill and offset all carry
the same ID. The final record has code 38, arity 2, text length 0,
then the ID and the two resolved values −12.75 and 6.125.

### Minor 4 viewport inputs

A full-viewport GeometryReader requires at least minor 4 and exactly two input
descriptors. Use type 3 for both. Put ID 1 first (width at 8704),
then ID 2 (height at 8712). The remaining 62 input cells are zero.
The host supplies binary64 values in logical points. Measure the content
area excluding Shaker controls and safe insets. Do not multiply by
the device scale. Accept zero on either axis even at first layout.
Before the first measurement the host supplies (0, 0). The guest
draws with zero dimensions, using no guessed or cached size.
Reject negative values, NaNs, infinities and values above 65536.
Validate both inputs before plan and action calls.

The compiler accepts a single GeometryReader with a named parameter
and one child. It may be the root, or the second of exactly two
direct children of a root ZStack. In the latter case the first child
must be a solid color. From 3.6 it may carry a single no-argument
`ignoresSafeArea()`. Both children receive the
entire viewport proposal. Padding, frames, additional siblings,
intervening containers and modifiers on the stack or reader prevent
this proof and are rejected. A reader inside a helper cannot inherit
a viewport from its caller.

A solid color used as a view emits a rectangle and fill (28 and 29).
Use a stored color, an explicit RGB Color or Color.white, Color.black
or Color.clear. A full-viewport background additionally gets a centered
frame (23) using both viewport dimensions. The shape, fill and frame
share one ID. The reader applies a top-leading frame (23, alignment 5)
to its own child before the stack ends. A zero proposal gives both
layers zero-sized frames. From 3.6 a background may paint beyond
its frame as described below.

Read the reader's size components in fixed frames or offsets. The
guest resolves the two components into the existing operations. The
host needs no expression evaluator. Both input descriptors are
required even for constant content.

On resize, supply the new pair together, rehydrate the installed
state, run the plan and validate the frame before publication. Keep
slot values, stable IDs and undo history. Do not apply an older frame
or an action redraw computed with stale viewport dimensions.

The host owns the layout limit. Measure the outer preview container
independently of guest content. Only an external change to that
container can trigger a resize. Ignore unchanged dimensions and
coalesce pending changes into the latest pair. Schedule at most one
resize redraw per display frame. Never synchronously feed a guest's
measured content or output frame back in as its next proposal.
Disable resize-driven redraws and retain the last good tree if the
host cannot separate external sizing from guest layout.

### Minor 5 collection replacements

Use minor 5 only if at least one action writes the record vector.
Type 7 keeps the existing count, row layout and key rules. The same
module may use minor 4 viewport inputs, with the same two descriptors.
All earlier versions keep their existing write restrictions.

For type 7 at slot i, bit i of a tap's declared mask authorizes the
candidate count cell and the entire candidate row span 12800..<14848.
It never grants access to size heights or the current rows. The actual
mask must select that bit to change either count or rows. Treat the
bit as one logical replacement. Require every unused field and every
row from the new count through row 31 to be all zero, including after
a shrink or reset. Validate the whole candidate vector independently
after every action that writes the collection. Once the call returns
and before redraw, recheck the count against 32, key uniqueness,
field types, unused bytes and schema. At row 33
refuse the replacement and preserve all prior state. Never install
a prefix of the list.
Reject writes outside the selected cells and spans.

An action can replace the vector with an array of literal
memberwise record initializers, or clear it with `[]`. Set the slot
bit even for an identical replacement, including clearing an empty
list. Always publish the complete replacement on success.

Use declaration order and field labels. Accept only signed wasm32
Int literals, Bool literals, nil or a declared payload-free enum
case such as `.up`. A field cannot read scalar state or evaluate
an expression. Omitted fields use their own declared defaults, such
as `merging = false` or `entering: Direction? = nil`. A field with
no default is required. Reject duplicate keys at the second key,
out-of-range literals at the invalid value, and unknown enum cases
at the offending case name during compilation. After return the host
must also reject duplicate keys, invalid Int encodings, enum tags
outside 0...case count and noncanonical Bool values.

Reserve one unit of fuel per assignment. Each action writes at most 32
distinct slots. A replacement clears exactly 256 candidate cells and
sets at most 256 literal cells. No work depends on an unbounded count.
In 3.5, append, removeAll (including filter removal), filter assignment,
subscript mutation and editing one field are unsupported. Refuse
them with a diagnostic naming the unsupported mutation. Check the
known row count against 32 and the tighter snapshot limits at compile
time. Do not truncate.
The guest finishes checked scalar computations and fuel checks before
any stores. Stage all scalar and vector changes together. Copy selected
values into a private state, rehydrate both banks and render a fresh
frame. Reject invalid output, stale events or mismatched layouts
without publishing either the scalar or vector change. Preserve the
last installed banks, tree, undo history and IDs on any failure.

### Minor 6 state and rendering

These are the agreed assignments for the entire 3.6 series. Check
support for each actual type, record, signature and action. Refuse
unsupported features before installation. A minor alone does not
enable any feature. Retain the 3.5 memory, exports, function types,
limits, tap events and optional viewport pair. The current compiler
enables the optional Bool, optional enum, bounded set and writable
size additions, clip, shadow, opacity and scale operations 35, 36, 37
and 39, font operations 40 and 41, multiline alignment 42 and
background safe area coverage 48. It can also write individual rows.

**State descriptors.** The following tags extend the 3.5 state types.
The initial cell and both state banks use the same encoding. Validate
whole cells before calls, copy current state to candidate state, check
returned masks and candidate values after each action and before redraw,
and preserve both installed banks on any failure.

* Type 5 is Bool?. A whole u64 is 0 for nil, 1 for false or 2 for true.
  Reject all other values including a nonzero upper half. A Bool? is
  distinct from Bool for migration. The guest traps before plan or
  action stores for any invalid tag or mismatched candidate cell. It owns one ordinary mask bit.
  The compiler accepts explicit Bool? with a nil, false or true literal,
  assignments of these literals, tests against nil using == and !=,
  and ?? with a Bool literal in conditions. The guest computes flags
  for the existing condition and text operations. No optional tags
  reach the renderer.
* Type 9 is a named optional enum. After the property name read u8 enum
  name length, u8 case count (1...32), two zero bytes, the enum name,
  then the case names each prefixed by its u8 byte length. Use the same
  identifier, case order, uniqueness and tag rules as a type 9 field.
  Zero means nil. Refuse layout changes on migration and inconsistent
  descriptions of the same enum. One ordinary mask bit selects the tag.
  The compiler accepts the same payload-free enum for a row field
  and state. Initialize or assign nil or an implicit member. Conditions
  can compare a slot to nil or a case with == and !=. Use nil for an
  absent value. The ambiguous shorthand .none is refused.
* Type 8 is one bounded Set<Int> per screen. No descriptor suffix.
  The initial cell is zero. The live cell is the count 0...32.
  Current members occupy 11520..<11776 and candidates 15104..<15360.
  Use 32 standard wasm32 Int cells with zero high halves, strictly
  increasing in signed order. Zero unused cells. Its mask bit covers
  the candidate count and that 256-byte span together. Both spans are
  zero without a set. Keep 11776..<12800 and 15360..<16384 zero.
  The compiler accepts an empty initial set, assignment of up to
  32 literal Int values (canonicalized by signed value), insert and
  contains of a single literal Int, and reset with an empty list.
  Layout conditions can also test membership of an Int row field.
  An insert of an existing value succeeds at any count and returns
  the set bit with unchanged members. A 33rd distinct value traps
  before any store. The guest first checks both counts, member spans,
  strict ordering and padding, including before a reset. Each search
  and shift visits at most 32 members. Charge one fuel unit for the
  assignment or insert, as for a scalar write. Independently check the
  resulting whole set before publication even when the count is unchanged.
* A writable type 10 uses the existing paired size layout. One bit
  selects both candidate components. The compiler accepts assignment
  of .zero, CGSize.zero or CGSize(width:height:) with two signed finite
  literals in −65536...65536. Require 3.6 for a declared size write
  even if the value is always zero. Read-only sizes still require 3.3.
* A type 7 writer may append a memberwise record or replace a row
  by index. Both require minor 6 and use the complete 3.5 candidate
  span, count and mask bit. There is no additional wire operation.
  The host must validate the whole candidate vector before redraw.

For example, with a record slot `tiles` and an Int slot `nextID`,
`tiles.append(Tile(id: nextID, row: 1, col: 0, value: 2))` followed
by `nextID += 1` uses the original ID. The index in `tiles[selected] = …`
is a zero-based position, independent of the row's ID. Fields accept
the same literals and omitted defaults as a full replacement, plus
matching Int, Bool or optional enum state. An index accepts an Int
literal or Int state. If an earlier statement assigned a scalar used
by a row edit, the edit sees the new value. Moving `nextID += 1`
before the append above therefore gives the tile the incremented ID.
The guest keeps those results in private Wasm locals until every check
passes. A later scalar assignment cannot change the row the guest
has already prepared. For example, incrementing `nextID` before
and after the append stores the middle value in the row.

Before writing anything the guest checks the current count, field
ranges, key uniqueness and scalar inputs. An append needs room in both
the record bank and the largest possible snapshot. An indexed write
needs an existing position. The key must differ from every other row's
key. The old key at the replaced index can stay. Charge one unit per
row during validation, one per row during the new key check and one
for the edit.

An action can combine whole replacements, appends and indexed writes.
Validate the input vector once before a sequence containing row edits.
Check each edit against the count and keys left by earlier statements.
For example, after `tiles = []` and two appends, index 1 exists and the
two appended IDs must differ. A later clear cannot hide an invalid edit.
A replaced key is available for reuse on the next append.

After all checks succeed, clear the 256 candidate cells and start with
the last whole replacement or the declared fields of the original rows.
Apply subsequent edits in order at their checked positions. Preserve the
current bank, zero all padding and unused rows, and return the vector bit
even when the count is unchanged. On any trap, including overflow in a
later scalar update, neither bank changes.

Field assignments, filtered removal and arbitrary Swift expressions in
a record argument still require further compiler support.

**View operations.** Use the previous completed target ID, empty text
and the exact argument counts below. All numeric values must be finite.
Apply modifiers in order. Font operations target Text or a completed
text key. Other operations target a completed view. There are no new
imports, event kinds, host evaluations or persistent scratch regions.

| Code | Operation | Arguments |
| ---: | --- | --- |
| 35 | Rounded clip | Radius f64 in 0...65536 |
| 36 | Default shadow | Radius f64 in 0...65536 |
| 37 | Opacity | Alpha f64 in 0...1 |
| 39 | Centered uniform scale | Factor f64 in 0...16 |
| 40 | Font weight | u64 index, 0 regular, 1 bold, 2 black |
| 41 | System font | Size f64 in 0...65536, weight as in 40, design u64 0 default or 1 rounded |
| 42 | Multiline alignment | u64 index, 0 leading, 1 center, 2 trailing |
| 48 | Ignore all safe areas | No arguments |

Use `.cornerRadius(16).shadow(radius: 8)` for a rounded card casting
a shadow. Emit 35 with 16.0 then 36 with 8.0 on the same completed
view. Reversing the modifiers clips the shadow too. Preserve both
records even at radius zero. A radius is a single finite numeric
literal. Refuse custom shadow colors, offsets and explicit antialiasing.
Both operations require minor 6 in the schema and frame, including
when the only use occurs in an inactive arm. Reject an unsupported
operation before replacing the last valid tree.

For `cream.ignoresSafeArea()` in the root ZStack described above,
append 48 after 28, 29 and 23 on the same background ID. Extend
only the solid paint to all safe area edges. Keep both layout frames
and the reader's proposal unchanged. Refuse region or edge arguments,
other targets and intervening modifiers. A background without 48
retains its original coverage.

Apply 42 only to Text or a completed text key. For example,
`Text(message).font(.subheadline).multilineTextAlignment(.center)`
emits 10 then 42 with index 1 on that text. Apply alignment to lines
within the text. It does not position the view inside its parent.
Both 42 and 48 require minor 6 even in an inactive arm.

Use a centered uniform scale and opacity on the completed view.
The guest resolves both values for each row before writing the frame.

```swift
TileFace(value: tile.value, size: tileSize, width: width, height: height)
    .scaleEffect(tile.entering == nil ? 1 : 0.6)
    .opacity(tile.entering == nil ? 1 : 0.4)
    .offset(x: x, y: y)
```

Apply 39, 37 and 38 in that order to the same ID. A nil tag emits
1.0 for both effects. Any valid nonzero tag emits 0.6 and 0.4 here.
Keep the layout size unchanged. Scale around the center before applying
the offset. View opacity affects the whole subtree. Color opacity
continues to multiply only that color's alpha. Both effects require
minor 6 even for an empty collection or an inactive arm. Refuse anchors,
per-axis scales and out-of-range values in either arm.

For example, `.font(.caption2.weight(.bold))` emits 10 with index 10
then 40 with index 1. A separate `.fontWeight(.regular)` emits 40
with index 0. For `.font(.system(size: 23, weight: .black, design: .rounded))`
use 41 with (23.0, 2, 1). Omitted weight and design each default to
index 0. Both 40 and 41 require minor 6 for the whole screen, even
when a row or arm using them is absent from the current frame.

Represent a solid color view by a rectangle and fill. For nested
geometry accept only a proven full-viewport proposal, with no new
input IDs. Keep layout math and helper calls in the guest. Lower ranges
and filtered rows into existing records. A key moving between two
complementary partitions of the same collection must keep its node
and descendant IDs. Distinguish unrelated loop sites. Reject duplicate
keys before filtering, collisions, budget overruns and unsupported
layouts. Toolbar symbols, plain accessibility labels, appearance,
drag, scheduled work and animation bindings are deferred to 3.7.


## Snapshot at 16384

A successful plan returns 16...49152 bytes. Copy that many bytes and
validate before rendering. Zero, negative or larger lengths are errors.

| Offset | Type | Content |
| --- | --- | --- |
| 0 | 4 bytes | ASCII FTV3 |
| 4 | u16 | Minor version, 0 through 6 |
| 6 | u16 | Record count, 1...1024, including structural markers |
| 8 | u32 | Exact byte length, equal to the export result |
| 12 | u32 | Reserved, zero |

Each record has a 12-byte header, then argument cells and text without
padding. The header is opcode u8, argument count u8, text byte length
u16 and node ID u64. Require the exact arity of the opcode and at most
eight arguments. A cell is u64 unless specified otherwise. Allow at most
32,768 bytes of strict UTF-8 per literal. Empty text is required wherever
the table omits text. Check lengths against remaining bytes before every
read or allocation. Consume exactly the advertised records and bytes.

Use opaque nonzero 64-bit node IDs. Keep all bits, including in JavaScript.
Each view, key, and conditional introduces a unique ID. Modifiers and
structural markers repeat the ID of their target. Scope animation identity
to project, screen, node ID and view kind. Generate IDs from structural
identity and explicit stable keys. Preserve them across state changes,
literal edits and reorderings of keyed collections. Never use byte offsets,
render order, mutable values or the current frame number as identity.
Give branch sites and their children separate identities. The screen ID is also unique. Reject duplicate
keys and collisions. Render one concrete subtree per item in the guest,
with stable per-item keys. No host expression evaluator or loop expansion.

## Operation assignments

Exactly one screen comes first with a name matching the schema. It may be
followed by a single color scheme request, then one root view. Limit
nesting to 32 including branches and keys. Stack and zStack contain children and
close with code 4 repeating the opener ID. Modifiers apply to the most recently completed
view at the same level. Key fragments occur only inside one open key and
use its ID. Reject invalid targets, unmatched markers and trailing roots.
For the shared subset, accept only the codes the renderer implements.

| Code | Name | Arguments in order | Text |
| ---: | --- | --- | --- |
| 0 | screen | navigation flag | Screen type |
| 1–2 | reserved | State now lives in FTS3 | |
| 3 | stack | horizontal flag, alignment, spacing present flag, spacing f64 | |
| 4 | end | | |
| 5 | text | verbatim flag | Literal |
| 6 | beginKey | | |
| 7 | keyLiteral | | Literal |
| 8 | keyInt | resolved Int cell | |
| 9 | endKey | | |
| 10 | font | font index | |
| 11 | color | named color index | |
| 12 | button | action ID | Resolved title |
| 13 | buttonStyle | style index | |
| 14 | expandBoth | | |
| 15 | inset | | |
| 16 | navigationTitle | | Title |
| 17 | preferredColorScheme | 1 light, 2 dark | |
| 18 | ifBool | selected flag | |
| 19 | otherwise | | |
| 20 | endIf | | |
| 21 | keyChoice | selected flag | |
| 22 | foregroundRGBA | red, green, blue, alpha as f64 | |
| 23 | frame | width mode, width f64, height mode, height f64, alignment | |
| 24 | paddingEdges | edge mask, amount f64 | |
| 25 | zStack | alignment | |

Flag values are exactly 0 (false) or 1 (true). For 3, alignment 0 means center,
1 and 2 mean top/bottom or leading/trailing. Require zero spacing if
absent. Codes 10, 11 and 13 use the FTV2 zero-based orders.
Fonts are largeTitle, title, title2, title3, headline, body, callout,
subheadline, footnote, caption, caption2. Colors are primary, secondary,
red, orange, blue, green, purple, pink. Button styles are automatic,
bordered, borderedProminent.
Code 12 must reference a declared tap action. The screen owns code 17.
It expresses a host preference and grants no host access.

Both arms have explicit boundaries. For a view emit 18, true arm, 19,
false arm, 20 with the same branch ID on all three markers. Only the
selected arm contains rendered children. The other arm is empty. An
absent else still has its marker. Validate each arm independently with
no open child crossing a boundary. For an interpolated conditional use
21 inside a key followed by exactly two 7 records in true/false order
with the same key ID. The guest selects the flag and only the selected
literal contributes text. Never append both. Reject an incomplete pair.

Color channels are finite in 0...1. Dimension modes are 0 unspecified,
1 fixed, 2 expand. Use zero for unused dimensions. Alignment order is
center, leading, trailing, top, bottom, topLeading, topTrailing,
bottomLeading, bottomTrailing. Padding uses bits 1 top, 2 leading,
4 bottom and 8 trailing. Require a nonempty mask without other bits.
Require finite numbers, sizes in 0...65536 and signed spacing and
padding in −65536...65536. Reject invalid enum values and extra flags.

### Minor 1 operations

| Code | Name | Arguments in order |
| ---: | --- | --- |
| 28 | shape | kind, corner radius f64 |
| 29 | fill | red, green, blue, alpha as f64 |
| 30 | background | red, green, blue, alpha as f64 |
| 56 | titleDisplayMode | 0 automatic, 1 inline, 2 large |
| 57 | defaultScrollAnchor | UnitPoint index |

All five operations have empty text. A shape introduces a leaf with
a fresh node ID. The kind is 0 rectangle, 1 roundedRectangle, 2 circle,
3 capsule or 4 ellipse. Only roundedRectangle takes a radius, finite
in 0...65536. Require zero for the other four kinds. Require exactly one
fill immediately after each shape with that shape's ID. Reject fills
on any other node. A background or navigation modifier repeats the
completed target's ID. All RGBA channels must be finite in 0...1.
For code 57 use 0 center, 1 top, 2 bottom, 3 leading, 4 trailing,
5 topLeading, 6 topTrailing, 7 bottomLeading and 8 bottomTrailing.

A fill, text foreground or background accepts a constant color.
Use `Color(red:green:blue:)` with optional opacity, or explicit
`Color.white`, `Color.black` and `Color.clear`. One literal
`.opacity(...)` multiplies the base alpha. Up to 64 private constant
colors can follow the state declarations.

A child view can also declare up to 16 computed Color properties
after its body. Each getter switches on one stored Int input with
1–64 distinct signed Int literal cases and a required default. Use
one constant color per arm. For example, a child can use
`Rectangle().fill(shade)` and declare the following property.

```swift
private var shade: Color {
    switch value {
    case -1: return Color.white
    case 2: return Color(red: 0.93, green: 0.89, blue: 0.82)
    default: return Color.black.opacity(0.5)
    }
}
```

The guest computes the channels once for each child evaluation,
including once per row in a ForEach. Each use emits a normal RGBA
record. No new host operation or minimum minor is required. These
getters share the layout instruction and local limits.

Scale, opacity, system font sizes and foreground, fill and background
colors can use ternaries up to eight levels deep. Compare an optional
enum field of the current row with `nil` using `==` or `!=`.
Alternatively compare a signed Int input with a signed Int literal using `==`, `!=`, `<`, `<=`,
`>` or `>=`. Both arms must be valid even for a constant test.
Size leaves are finite literals in 0...65536. Color leaves can
also use computed child colors or contextual `.white`, `.black`
and `.clear`. The guest selects values without changing IDs.
Selected colors use the existing records 22, 29 and 30.

```swift
Text("\(value)")
    .font(.system(size: value < 128 ? 28 : (value < 1024 ? 23 : 18),
                  weight: .black, design: .rounded))
    .foregroundColor(value <= 4 ? Color(red: 0.45, green: 0.38, blue: 0.31) : .white)
```

A file can define zero-argument `@ViewBuilder` methods in `extension View`
wrapping one `toolbarTitleDisplayMode` or `defaultScrollAnchor` call.
The wrapper may guard that call with an Apple-only `#available` list
ending in a wildcard and an `else { self }` fallback. For the non-Apple
Wasm target the wildcard selects the call. The host still validates the
modifier as it would for a direct call.

### Reserved groups

These numbers cannot be emitted or accepted until a versioned extension
defines their payloads and both ends enable them. Never skip unknown
records. Reserve the following space so the verifier can group its checks.

| Codes | Group |
| --- | --- |
| 26–27 | Grid and row |
| 31–34 | Keyed collection identity and record metadata. The guest flattens iteration |
| 43–47 | Text metrics and editing |
| 49–55 | Geometry, alignment and layout constraints |
| 58–63 | Toolbar, image, accessibility label and navigation |
| 64–79 | Lifecycle, drag, focus, timer and other input bindings |
| 80–95 | Animation transactions, transitions and stable keyed movement |
| 96–111 | Bounded collection state, optionals and sets |
| 112–127 | Explicit host service requests and responses |

## Atomic publication

1. For an edit, validate the candidate module and schema in isolation.
   Within one project and screen, match slots by property name and
   require the same type. Preserve retained values, initialize new names
   and drop removed names. Reject a conflicting type. A new screen starts
   from defaults. Stage the entire candidate before publishing anything.
2. For an event, verify the installed generation, node, action ID and
   event kind. Dispatch at most once on a private copy. The i32 result is
   an unsigned 32-bit write mask, including bit 31. Zero is a valid no-op.
   Bit i selects candidate cell i. Require a subset of the declared write
   mask. From minor 5 a type 7 bit includes the candidate row span.
   From minor 6 a type 8 bit includes its member span and a type 10
   bit includes its corresponding height cell.
   Reject any changed cell outside the returned mask, including
   unused cells. Validate every selected value before applying any of them.
3. Render the proposed state through a clean plan invocation using the
   same input snapshot. Reject invalid lengths, records, identity or
   resource use. Recheck the generation at commit. Publish the state,
   tree, bindings and animation identities together between events.
   An input-only redraw uses the same plan validation without writes.
4. A diagnostic, trap, timeout, stale event, malformed result or rejected
   redraw leaves the previous instance, state, undo history and tree
   intact. A failed event never consumes a successful undo entry.
