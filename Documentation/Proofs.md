# Experimental build-time contracts

A range proof is useful for questions like “can this addition trap before I
clamp a sensor reading?” The implemented plugin checks a declared input
domain, every supported arithmetic operation on reachable paths, and every
reachable return. It uses interval abstract interpretation over FTLS's
unoptimized typed scalar IR. There is no sampling and no runtime assertion.

```swift
// ftls:prove clampChannel(x: *) -> 0...255
func clampChannel(_ x: Int32) -> Int32 {
    if x < 0 { return 0 }
    if x > 255 { return 255 }
    return x
}

// ftls:prove brighten(x: 0...255, amount: 0...255) -> 0...255
func brighten(_ x: Int32, _ amount: Int32) -> Int32 {
    clampChannel(x + amount)
}
```

`*` means the complete domain of the declared type on the selected target.
Each argument range is an **assumption**. Here addition is safe because
the sum is in 0...510. Changing both inputs of brighten to * makes the
proof fail. Calling brighten from an unannotated function does not check
its preconditions. Require a contract on the entry point when that matters.

## Try it

```sh
swift build
.build/debug/swiftc --prove --timings Tests/Proofs/Channels.swift -o /tmp/Channels.wasm
.build/debug/swiftc --prove Tests/Proofs/Overflow.swift -o /tmp/Overflow.wasm
```

The first compilation checks three claims. The second intentionally fails.
The unbounded Int32 can overflow at `x + 10` before the range checks run.
Both files type check under ordinary Swift, which treats the directives
as comments. Stock swiftc performs no verification. FTLS also requires
explicit opt-in. Use `--prove` on the CI command that enforces the contracts.
Proof mode fails if there are no directives in the module. It rejects
likely mistakes such as `/// ftls:prove`, `// FTLS:prove` or a space
before the colon, even when another contract is valid. Arbitrary prose
and block comments are ignored. Check the count
in `metrics.pluginChecks` to detect removal of expected claims. For
agent-written code, pin the actual claims separately.

## Keep a reviewed policy outside the implementation

Save the following as `Channels.ftls`. Use an ordinary Swift source file
containing the two functions above **without** their inline contracts.

```text
prove clampChannel(x: Int32 *) -> Int32 0...255
prove brighten(x: Int32 0...255, amount: Int32 0...255) -> Int32 0...255
```

```sh
.build/debug/swiftc --proof-policy Channels.ftls Channels.swift -o /tmp/Channels.wasm
```

This mode checks the policy first, in order, then any additional inline
claims. Missing functions, changes to parameter names or types, duplicate
claims and an empty policy fail compilation. Each nonempty policy line
must be a typed contract. A policy function cannot use an inline proof to
satisfy a dependency. The embedding equivalent is
`RangeProofs(policy: SourceFile(name: "Channels.ftls", source: policyText))`.
The server reads the policy once at startup. Restart it to load changes.

Protect both the policy and its invocation through review. This protects
the specified conditions only. For example, returning a constant zero
would satisfy a 0...255 bound even if it were the wrong channel value.
No guarantee is made about unlisted functions or external callers.

## Specify what a clamp actually returns

The reviewed policy can test a stronger claim than the output bound.
Add cases after the corresponding `prove` line, for example in place
of the first line of the policy above.

```text
prove clampChannel(x: Int32 *) -> Int32 0...255
case clampChannel(x: Int32 -2147483648...-1) -> Int32 0...0
case clampChannel(x: Int32 0...255) -> Int32 == x
case clampChannel(x: Int32 256...2147483647) -> Int32 255...255
```

These three intervals cover every Int32. A negative input must return zero,
an in-range input must pass through unchanged and a larger input must return
255. A constant-zero implementation fails the second case. The verifier
checks each case for every input in its domain using abstract interpretation.
It counts each case in `pluginChecks`. The author is responsible for covering
the intended domain. Gaps and overlaps are allowed. An input outside the
base contract is rejected.

Equality here means the result equals the named original input. The analysis
tracks unchanged values through copies and branches. At a join it keeps
an input identity only if every reachable path agrees. It can also use a
singleton input range and a matching singleton output. Arithmetic and calls
discard identity, so an equivalent expression such as `x + 0` may fail.
A case never changes the facts available to callers, which use only the
base contract. These extra obligations belong to the reviewed policy.
Inline directives still express one range contract per function.

## Embed or extend

```swift
import FTLS
let compiler = Compiler(plugins: [RangeProofs()])
let artifact = try compiler.compile(sources: files, to: .arm64(.macOS))
print(artifact.metrics.pluginChecks, artifact.metrics.pluginNS)
```

Implement `CompilerPlugin.validate(_:)` to inspect parsed files, directives,
target and configuration. Return the number of checks completed or throw
a source diagnostic. Plugins are trusted Swift values registered by the
embedding program. A source file cannot load a dynamic library or execute a
macro. The compiler checks plugins once per build before body emission,
including parallel builds and edited server requests. Unchanged cached
artifacts retain the prior verdict. A failed validation produces no artifact.
The prototype lowers the annotated scalar functions a second time with
optimizations off. It does not reparse the source. Unannotated builds have
no proof search.

## Scope and trust

- Write one line comment per named function in the same file. Use parameter
  names in declaration order and nonempty inclusive decimal ranges. A callee
  needs an earlier contract in input order. A verified call checks every
  argument against the callee's assumptions and uses its declared output.
- Supported functions use signed integers up to Int64, unsigned integers
  through UInt32, locals, assignment, direct comparisons, if/else, returns,
  calls, checked addition, subtraction, multiplication, division and negation.
  The width of Int and UInt follows the target. The checker rejects value
  modules, unsupported widths, floats, loops, recursion and wrapping arithmetic.
- A branch narrows the intervals of directly compared locals. Joins take
  the smallest interval containing both paths. For arithmetic, the checker
  evaluates all endpoint combinations with overflow reporting, and excludes
  zero divisors. Division is monotone in each argument on each side of zero
  for a fixed other operand. The verifier checks both domain overflow and
  overflow in its own Int64 calculations.
- The analysis can lose correlations. It may reject a safe expression like
  `x - x` because it treats the two reads independently. A rejection means
  the plugin could not prove the claim. It need not imply a real bug.
- The guarantees are conditional on correct parsing, lowering, interval
  analysis and subsequent code generation. None of those has a machine-
  checked correctness proof. No optimization removes bounds or overflow
  checks based on plugin output. This prototype produces no independently
  checkable proof certificate.

## Design influences

[Rattle](https://github.com/anthropics/rattle) expresses preconditions and
postconditions in AnTT and generates obligations over MIR. It explicitly
identifies the trusted frontend and models the target for backend proofs.
FTLS borrows the idea of checking typed IR and naming the trusted boundary.

[Blood](https://github.com/anomalyco/blood) uses refinements to constrain
values. Its property tests and finite-state model checking serve different
purposes. FTLS starts with a small numeric domain that supports automatic
reasoning and predictable costs.

[Bend 2](https://github.com/bendlang/bend) separates application laws from
implementation and checks proof terms. Its documentation distinguishes the
verified kernel behind `--verdict` from the trusted translation feeding it.
FTLS supports separately reviewed claims. A small certificate checker
would make the verification less dependent on the implementation.
