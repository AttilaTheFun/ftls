# Headless application results

The initial FTLS path runs as an explicit part of a Swift build. Stock
Swift builds the entry point, framework imports, untouched app sources,
metadata, witnesses and runtime adapters. Bazel's execution log identifies
the compiler for each selected implementation. The app is linked by the
normal host toolchain. The coverage figures below exclude declarations,
generated wrappers, adapters and tests compiled by stock Swift.

## Method

Nimbus Linux ARM64, local/ci:24. Storybook and the original Visor
baseline used 8 vCPUs and 16 GiB. Visor overlay settings are below. Swift 6.4.2.
[Application instructions](Applications.md) give the pinned overlay,
inventory, driver, worker and measurement commands. Build at Bazel's
default fastbuild setting. All application invocations used six jobs,
local SwiftCompile actions, disabled remote caching and disabled remote
uploads. Run the unmodified checkout, apply the overlay and test each
configuration with test result caching disabled. Compare the same edit
on each side. A clean pair starts with `bazel clean` for each build.
Downloaded tools and repository caches can remain warm. Each end-to-end
time is a single observation on a shared machine. Small differences are
not evidence of a speedup or regression.

```sh
args="--jobs=6 --strategy=SwiftCompile=local --remote_cache= --remote_upload_local_results=false"
mixed="--@ftls//Toolchain:enabled --strategy=FTLSCompile=worker"
# Run in isomer/examples. Set prefix to an unused path outside the checkout.
prefix=/tmp/ftls-story-
bazel clean --symlink_prefix="$prefix"
bazel build --@isomer//headless --symlink_prefix="$prefix" $args $mixed \
    --execution_log_json_file=/tmp/build.actions --profile=/tmp/build.json \
    //isomer/headless/storybook_headless_application
bazel test --@isomer//headless --symlink_prefix="$prefix" $args $mixed \
    --nocache_test_results --test_output=errors \
    //isomer/headless/... //ftls_extracted:ExtractionTests
```

Omit `$mixed` for the stock overlay. For the initial unmodified run also
omit ExtractionTests. Keep the Bazel output symlinks outside the source
tree throughout. In this run the original examples/bazel-examples symlink
led the SwiftPM local package digest back into its own external repo
after a build. Moving those generated links outside and using
`--symlink_prefix=/` fixed the cycle. With links disabled use the paths
from `bazel info bazel-bin` and `bazel info bazel-testlogs`.

For the module-only numbers, build FTLS in SwiftPM release mode. Use
`Benchmarks module` with nine runs after warmup. Each fresh CLI invocation
compiles the same lifted input files to one ARM64 object, with whole-module
compilation and no Swift module emission. The median includes startup and
file I/O. Peak resident sizes are GNU time's KiB. The FTLS in-memory
column excludes process launch and source loading. Its incremental edit
changes a comment inside the first body, checks that one file was parsed
and compares output bytes to a clean rebuild. This differs from the
behavior-changing edit in the app build. No inference about full Swift
throughput follows from tiny modules.

## Storybook

Isomer `66fcdc2fdf8b26561874a2d35164efa8038107ed`, Bazel 9.1.1 and
rules_swift 4.4.0.isomer.6. The original action inventory shows the
following counts before conditional compilation or macro expansion.

| Module | Original action inputs | Lines | func declarations | FTLS contributions |
|---|---:|---:|---:|---|
| Storybook | 20 | 6,567 | 31 | Three local predicates and four view bodies from two files |
| ExampleApplication | 5 | 544 | 29 | None |

Storybook includes 2,637 generated StorySnippets lines. The other 3,930
lines include 169 lines of the shared highlighter. SwiftSyntax counted
545 closures, 131 opaque types, 111 @State attributes and 37 key paths.
No original file compiled independently with regular FTLS Fast. The
module failed at a conformance on PlatformStandIns.swift line 10.
ExampleApplication also had no standalone successes. Its first failure
was at ExampleApp.swift line 14.

| FTLS module | Source | Original ranges | Compiled |
|---|---|---|---|
| HighlightPredicates | SwiftHighlighter.swift | 75–77 | isIdentStart, isIdent, isDigit |
| StoryBodies | stories/Text.swift | 57–73, 77–94, 114–127, 131–139 | TextStylesStory, TextWeightsStory, TextTrackingStory and TextMarkdownStory body getters |

The selected declaration ranges cover 61 lines including braces and
signatures. The four getters are separate from the 31 explicit functions.
The two generated FTLS inputs have 5 and 63 lines. No complete original
file or full original module is claimed. The mixed application's own
execution log showed both FTLSCompile actions using workers. Two
SwiftCompileModuleInterface actions produced the stock modules and the
linked executable defined all seven manifest symbols.

### Correctness

All five unmodified headless test targets passed. Both overlays passed
those five targets plus ExtractionTests. This includes 24 Storybook tests.
The added test checks all Unicode scalar values. For a negative control,
change just the upper bound of isDigit from "9" to "8" in the extracted
source. The mixed test failed at 57 as expected. Restoring the source
passed. The edit required one FTLSCompile worker action and two link
actions, without Swift recompilation of the client.

The complete JSON replies for text.styles, text.weights, text.tracking
and text.markdown matched the unmodified executable on three consecutive
screen queries per story. Headless equality covers visible text and the
control hierarchy. It cannot establish pixel or layout equivalence.

### Build and execution time

The initial unmodified build took 234.180 s, with a 5.128 s Storybook
compile. It included cold dependency work and overlapped some development
activity. Use the matched pair for comparisons. With already-built
dependencies, first switching from the stock overlay to the mixed one
took 24.138 s including a bootstrap build of FTLS. The two native worker
actions overlapped, occupying 38.4 ms together, followed by 40.5 ms of
interface materialization. The residual Storybook SwiftCompile took
4.385 s.

| Clean overlay | Bazel s | Recorded action union s | Recorded compile union s | Outside recorded actions s | Storybook SwiftCompile s |
|---|---:|---:|---:|---:|---:|
| Stock | 262.041 | 250.904 | 221.834 | 11.137 | 4.706 |
| Mixed | 304.440 | 294.940 | 263.899 | 9.500 | 4.171 |

The mixed clean run came first and included building the compiler.
Both ran with remote caching disabled. The mixed run was 42.399 s slower
overall. Even a shared dependency, SwiftSyntax, took about 124 s in one
run and 148 s in the other. Bazel's default trace can omit short events.
The execution logs confirm 97 ms for the stock predicate spawn, 12 ms for
each FTLS spawn and 35 and 33 ms for the two Swift interface spawns.
The timings are from the spawn metrics' totalTime. The FTLS actions
compile seven definitions and the separate stock predicate action
compiles three. Stock Swift compiled the original views inside Storybook.

| Stock or mixed overlay | No-op s | Edit s | Compile action ms | Link actions ms | Outside recorded actions s | Restore s |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 0.238 | 2.398 | 73.80 | 1,304 | 0.999 | 2.271 |
| Mixed | 0.266 | 2.639 | 12.31 | 1,494 | 1.132 | 3.030 |

FTLS saved 61 ms in the edit's compile action. Other work dominated the
end-to-end result. Restoring the same change took 65.36 ms of stock
compilation and 14.28 ms of FTLS compilation.

| HighlightPredicates | CLI ms | Peak KiB | Object bytes | FTLS in-memory µs | FTLS comment edit µs |
|---|---:|---:|---:|---:|---:|
| Swift -Onone | 59.924 | 117,360 | 4,280 | | |
| FTLS -Onone | 8.710 | 21,316 | 1,472 | 35.75 | 29.21 |
| Swift -O | 62.249 | 123,340 | 1,656 | | |
| FTLS -O | 8.256 | 21,324 | 1,328 | 38.25 | 35.37 |

For -Onone, median FTLS parse, index, check/lower and encode times were
8.13, 9.75, 9.58 and 6.17 µs. The comment edit reused two of three
functions. With -O it reused one because of inlining.

Run `Benchmarks headless` with `ISO_STORYBOOK_STORY=state.observableobject`,
five launches and four additional requests each. All 25 mixed replies
matched the original screen. Medians include the launch wrapper and
measure time to complete the first ls reply, then the subsequent 20
round trips. This story exercises the application shell.

| App | Unstripped bytes | Startup ms | ls ms | Peak KiB |
|---|---:|---:|---:|---:|
| Original | 146,568,816 | 195.23 | 192.29 | 46,480 |
| Mixed | 146,612,528 | 204.25 | 189.44 | 46,100 |

## Visor

Visor `158df38166e31433bd1bf235f0cb855191659a2c`, Bazel 9.3.1 and
rules_swift 4.4.0.isomer.5. The initial unmodified headless build
took 332.499 s with 269.528 s covered by recorded Swift compile actions.
The VisorProtocol, VisorClient and VisorUI compiles occupied 5.044,
7.635 and 11.431 s respectively.

The inventory covers five original module actions, excluding other
application and third-party libraries. The denominator is 315 inputs,
22,120 physical lines and 945 explicit function declarations. None of
the five original modules or 315 standalone files compiled as-is through
the regular Fast profile. The first module diagnostics were unsupported
conformances or unexpected top-level syntax.

| Module | Files | Lines | Functions | Closures | Async functions | Array types | Probes | Candidates |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| VisorHeadless | 4 | 114 | 8 | 3 | 3 | 1 | 8 | 2 |
| VisorProtocol | 123 | 5,185 | 120 | 62 | 0 | 120 | 134 | 4 |
| VisorServices | 20 | 547 | 49 | 4 | 12 | 5 | 19 | 2 |
| VisorClient | 67 | 8,232 | 551 | 278 | 293 | 245 | 474 | 3 |
| VisorUI | 101 | 8,042 | 217 | 1,019 | 11 | 82 | 254 | 2 |

In the first inventory at 9c1f2cc, 13 of 889 probes produced candidate
exports. Raw String enum support was added after that inventory. The scanner attempts independent
functions, enum declarations and direct View conformers. It can identify
empty functions that contribute no behavior and miss functions requiring
peer declarations. Six Visor results are empty fixture or service methods.
In Storybook six of 158 declaration probes produced exports. The seventh
tested implementation, isIdent, needs isIdentStart in the same module.

### Visor baseline and isolated modules

The original fixture launched with `env fixture=snapshot fixture.screen=chat`.
The two feature-map test targets passed 53 and 28 tests respectively.
The app reported the offline sync conversation in its first ls reply.

The following measurements used a separate six-CPU, 12 GiB Nimbus
container on the same image. DigitParsing is two files and SymbolLayout
one. Each has two functions. As with Storybook, use nine warm CLI samples
and nine in-memory samples. All builds used the selected source text
from the same pinned revision.

| Module and mode | Compiler | CLI ms | Peak KiB | Object bytes | FTLS in-memory µs | FTLS comment edit µs |
|---|---|---:|---:|---:|---:|---:|
| DigitParsing -Onone | Swift | 57.695 | 116,536 | 6,096 | | |
| DigitParsing -Onone | FTLS | 8.252 | 21,452 | 2,104 | 40.29 | 26.29 |
| DigitParsing -O | Swift | 56.986 | 123,428 | 1,512 | | |
| DigitParsing -O | FTLS | 8.405 | 21,444 | 1,840 | 47.96 | 31.33 |
| SymbolLayout -Onone | Swift | 61.018 | 116,580 | 2,416 | | |
| SymbolLayout -Onone | FTLS | 8.918 | 21,324 | 1,480 | 39.29 | 26.87 |
| SymbolLayout -O | Swift | 56.671 | 123,508 | 1,624 | | |
| SymbolLayout -O | FTLS | 6.834 | 21,324 | 1,352 | 39.71 | 27.79 |

Median FTLS parse, index, check/lower and encode times in µs were
9.88, 5.42, 15.42 and 7.50 for DigitParsing -Onone, and 10.38, 6.63,
14.71 and 4.67 for SymbolLayout -Onone. Each edit reused one function.
Stock Swift produced the smaller optimized DigitParsing object.

### Visor mixed implementation

Use `ApplicationOverlay visor --paths` with the pinned revision. FTLS
80bd9ec on a fresh 6 CPU, 8 GiB lease analyzed the mixed application
and ExtractionTests with `--nobuild` before timing the clean pair.
Use the same six job limit, remote cache settings and execution log
options as Storybook. In the Visor root, build
`--config=headless //applications/visor_headless` and test
`--config=headless //tests/feature_map_tests/... //ftls_extracted:ExtractionTests`
with the two compiler configurations. No drive config is needed.

| Host module | FTLS module | File | Original declaration lines | Implementations |
|---|---|---|---|---|
| VisorProtocol | DigitParsing | JSONValue.swift | 263–270 | hexDigit |
| VisorProtocol | DigitParsing | SocketFileURL.swift | 72–79 | hexValue |
| VisorProtocol | PathBodies | ConnectionPath.swift | 7–14, 17–23 | matches, title |
| VisorProtocol | PathBodies | ContainerState.swift | 16–24 | label |
| VisorProtocol | PathBodies | SuperCompactStatus.swift | 12 | Phase.ended |
| VisorClient | AppearanceBodies | VisorAppearance.swift | 9–15 | title |
| VisorUI | SymbolLayout | QRCode.swift | 58, 60–68 | dataLength, rawDataModules |

These are nine implementations in seven files, 58 original declaration
lines including signatures and braces. Five are explicit functions and
four are getters. Three original files were parsed whole by the FTLS enum
front end. Phase is an extracted nested declaration. The other inputs
were lifted functions. The seven FTLS input files occupy 98 physical
lines. Host wrappers remain stock. This is partial coverage of three
of the five inventoried modules. VisorServices and VisorHeadless remain
entirely stock.

All four FTLSCompile actions used workers, taking 11 ms for DigitParsing,
52 ms for PathBodies, 13 ms for AppearanceBodies and 48 ms for SymbolLayout
in the clean run's execution log. Stock Swift materialized their interfaces
in 48, 51, 39 and 47 ms respectively. The app defined all nine manifest
symbols. All 25 mixed chat screen replies in the first five launches matched
the original snapshot. A longer check exposed a transient difference,
described below.

Both stock and mixed overlays ran the same feature-map and extraction
tests. Both passed all 81 feature-map tests and both extraction tests. Intentionally editing the upper bound for hexValue's decimal case
from 57 to 56 produced an incorrect answer for 9, caught by the extraction
test. Restoring it passed. This is a check of invalidation and of actual
native behavior through the Swift module boundary.

| Clean Visor overlay | Bazel s | Recorded action union s | Recorded compile union s | Outside recorded actions s |
|---|---:|---:|---:|---:|
| Stock | 316.354 | 314.074 | 268.436 | 2.280 |
| Mixed | 320.704 | 318.177 | 280.710 | 2.527 |

The mixed run came first. It was 4.35 s slower overall. The stock
DigitParsing and SymbolLayout spawns took 81 and 102 ms. The unchanged
stock compiler was still responsible for large modules. Its VisorUI
compile alone took 11.01 s on the stock overlay and 12.17 s on the
mixed one. The timings show no end-to-end win on this workload.

| Chat fixture | Unstripped bytes | Startup ms | ls ms | Peak KiB |
|---|---:|---:|---:|---:|
| Original, separate lease | 167,746,224 | 653.93 | 447.11 | 67,664 |
| Stock overlay | 167,747,784 | 636.61 | 449.31 | 67,816 |
| Mixed | 167,751,864 | 676.86 | 487.67 | 67,688 |

For each row the fixture ran five times with four more requests per
launch. The first stock-overlay attempt reported a different first
response and stopped. It did not save that response. The next full run,
reported here, saved a first reply identical to the original. A separate
repeat compared all 25 replies successfully. After adding mismatch
capture another stock launch differed on its first reply. Exactly one
entry in screen.texts, “Waiting for approval”, was absent. All other text
and the element tree matched. The original
cause is unresolved. When comparing with `--screen`, a mismatch also
saves the offending reply to a sibling file ending in .mismatch.

A further 20 launches per overlay used `--runs 20 --requests 2` with
`--replies` pointing to a new directory for each. The stock overlay
matched on all 60 replies. The mixed overlay matched on 59 of 60. Its
fourth launch omitted the same line on the first reply. Both subsequent
replies matched. Thus both configurations exhibited the first-response
difference. Every second and third reply matched in this check. No
fields were removed or ignored in the comparison.

| Visor overlay | No-op s | Edit s | Compile action ms | Link action union ms | Outside recorded actions s | Restore s |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 0.282 | 2.212 | 88.92 | 1,844 | 0.252 | 1.835 |
| Mixed | 0.414 | 2.331 | 15.31 | 2,025 | 0.289 | 2.234 |

The edit was to the extracted DigitParsing_SocketFileURL.swift file.
The mixed execution log recorded one FTLSCompile worker and two CppLink
spawns. The stock log recorded one SwiftCompile, one SwiftAutolinkExtract
and one CppLink. Restoring the change took 74.66 and 25.55 ms of
compilation respectively. The fast compile did not offset linking and
build system costs. Both apps need substantially more code running through
FTLS before whole-app compile throughput is a useful comparison.

## Follow-up on interleaved Visor edits

The later overlay at the same Visor pin includes SymbolLayout, TextHelpers
and DigitParsing. These measurements concern six extracted files and
17 free functions. They do not change the headless coverage totals above.

On Nimbus Linux ARM64 with eight vCPUs and 16 GiB, run the release build of
`Benchmarks visor --worker` as in [Applications](Applications.md) with
31 rounds. Each round changed one comment in the first function in each
module, then replayed the three requests with fresh and incremental
sessions in alternating order. Every object matched the original bytes.
Medians include three worker round trips and object writes.

| Session | Files parsed | Functions reused | Median ms |
| --- | ---: | ---: | ---: |
| Fresh, repeated arguments parsed each time | 6 | 0 | 4.962 |
| Incremental, repeated arguments parsed each time | 3 | 14 | 4.811 |
| Fresh, cached argument parsing | 6 | 0 | 4.290 |
| Incremental, cached argument parsing | 3 | 14 | 3.976 |

The two configurations ran sequentially on one lease. A separate debug
comparison with the old single-session driver confirmed six files were
parsed and zero functions reused even with incremental mode enabled.
A Bazel action can land on a different worker. These timings exclude
Bazel scheduling, linking, materialization and UI work.

With `--worker` omitted and nine rounds, a single optimized Swift caller
linked to each implementation produced matching checksums. Both object
sets were optimized. The results below include runtime helper calls.
The text checksum uses output lengths. All times are medians in ms.

| Workload | Stock Swift | FTLS |
| --- | ---: | ---: |
| Digit parsing | 0.102 | 0.267 |
| QR grid reads | 0.565 | 0.866 |
| QR multiplication | 0.373 | 1.008 |
| QR remainder | 0.178 | 0.622 |
| Message, version and path text | 10.616 | 11.388 |

Stock Swift was faster on every workload. QR remainder used roughly
3.5 times as much time under FTLS. Profile array operations and generated
arithmetic before drawing conclusions about the source of that cost.

## Expanded headless verification

FTLS `321accd633b15a458e212eceb918713a48adda62` on Nimbus Linux ARM64,
local/ci:24, 8 vCPUs and 16 GiB. These runs shared the host with CI and
measure correctness only. Do not use the earlier timing tables for this
larger selection. Build the pinned mixed configuration first on a fresh
lease, then omit the mixed flags and rebuild the same overlay with the
official toolchain. Dependencies may be cached across the switch. Keep
test result caching off for both. Add `--@ftls//Toolchain:timings` to the
mixed flags to see the worker's input and function counts.

### Storybook at Isomer 66fcdc2

Both configurations passed all five original headless targets including
24 Storybook tests, plus ExtractionTests. The execution log showed two
uncached FTLSCompile worker actions. The stock rebuild ran SwiftCompile
for the predicates, Storybook and its application. The linked mixed
binary defined all 14 mapped symbols, with no extra generated functions
in those manifests. Original declaration ranges span 185 lines in three
of the 20 Storybook inputs. The host continues to compile the application
entry point, the view witnesses and the Isomer adapter.

| Original source | Original lines | FTLS implementations |
|---|---|---|
| SwiftHighlighter.swift | 75–77 | isIdentStart, isIdent, isDigit |
| stories/Text.swift | 57–73, 77–94, 98–110, 114–127, 131–139 | Styles, weights, decoration, tracking, Markdown |
| stories/Text.swift | 168–190, 194–212, 216–230, 234–246 | Lines, custom fonts, label, fitting |
| stories/Layout.swift | 74–97, 232–248 | Frames and spacers, layout priority |

Run `Benchmarks headless` for each of the eleven [story identifiers](Applications.md#stateless-view-bodies)
with `--runs 2 --requests 2 --replies "$capture/$story"`, creating
the capture parent first. Run `Benchmarks compare-replies` on each pair
of story directories with the same counts. All 22 first replies and
44 subsequent replies matched, with no variations within a story. These
checks cover complete headless JSON including control order. Pixel layout,
font rendering and graphical interaction need separate validation.

### Visor at 158df38

The mixed build ran five uncached worker actions. The headless executable
defined all 30 mapped original declarations. Four generated adapters are
excluded. The 198 original lines come from 13 of the 315 action inputs
in the five-module inventory above. No original module was compiled
entirely by FTLS.

| Host module | FTLS module | Files | Declarations | Original lines |
|---|---|---:|---:|---:|
| VisorProtocol | DigitParsing | 2 | 2 | 16 |
| VisorProtocol | TextHelpers | 4 | 9 | 68 |
| VisorProtocol | PathBodies | 5 | 8 | 44 |
| VisorUI | SymbolLayout | 1 | 10 | 63 |
| VisorClient | AppearanceBodies | 1 | 1 | 7 |

The original file ranges and declarations below are ordered by source
position within each file. Counts include getter declarations.

| File | Lines | Implementations |
|---|---|---|
| AgentKind.swift | 13–19, 22, 47 | AgentKind.title, AgentKind.startable, AgentKind.tool |
| AgentMessageMarkers.swift | 37–39, 42–44 | outboundText, inboundText |
| Base64URL.swift | 6–18, 20–45 | encode, decode |
| ConnectionPath.swift | 7–14, 17–23 | ConnectionPath.matches, ConnectionPath.title |
| ContainerState.swift | 16–24 | ContainerState.label |
| JSONValue.swift | 263–270 | hexDigit |
| PushKind.swift | 20–29 | PushKind.title |
| QRCode.swift | 13, 58, 60–68, 136–143, 145–157, 159–168, 192, 230–241, 352, 356–362 | isDark, dataLength, rawDataModules, multiply, divisor, remainder, dark, alignmentPositions, finderHistory, finderPenalty |
| SharedFolder.swift | 24–26, 30–32, 36–43, 45–49 | host, guest, rest, trimmed |
| SocketFileURL.swift | 72–79 | hexValue |
| SuperCompactStatus.swift | 12 | SuperCompactStatus.Phase.ended |
| VersionTitle.swift | 5–8 | of |
| VisorAppearance.swift | 9–15 | VisorAppearance.title |

The stock rebuild ran SwiftCompile for DigitParsing, SymbolLayout and
TextHelpers plus the original host enums in VisorProtocol and VisorClient.
It ran no FTLSCompile actions. With `env fixture=snapshot fixture.screen=chat`
and `--runs 5 --requests 4`, the two captures matched on all five first
responses and twenty follow-up responses. Neither varied in this sample.
The intermittent first-reply difference described in the earlier run
remains possible. This fixture does not exercise every mapped function.

Both configurations passed the uncached feature-map tests (53 in
feature_map_tests and 28 in feature_map_chat_tests) and all three
ExtractionTests. The latter include exhaustive byte-pair multiplication
for the QR code, grid checks for versions 1 through 40, and enum cases
that the chat fixture alone cannot cover.

## Isolating the QR remainder cost

The 48-byte workload builds a new divisor for each degree from 1 to 30.
Its data loops call multiply 48 × 465 = 22,320 times. The divisor loops
add 9,455 coefficient products and 465 root updates. Each of those
32,240 calls runs eight steps. The inner data loop also calls the
FTLS byte array runtime twice for reads and once for a write. The stock
whole-module object has no external call to multiply from remainder.

Use the same generated Visor overlay as above. From the FTLS root run

```sh
.build/release/Benchmarks visor --isolate-qr --runs 16 \
  --driver .build/release/swiftc --sources /root/visor/ftls_extracted
```

This diagnostic builds two primary files per compiler with optimization,
checks that each loop object still references an external multiply, and
cross-links all four pairings with the same Swift caller and array runtime.
The first round warms all four processes. Subsequent rounds rotate order,
reversing direction every four rounds. Each sample averages 32 full sweeps.
Every binary must return the same checksum and the same 465 result bytes.
Compare only within this experiment. Splitting stock Swift prevents
whole-module inlining across the multiplication boundary.

On the Nimbus Linux ARM64 diagnostic run, swapping just the multiplier
had a larger effect than swapping the remaining functions. The shared
machine was under load, so the magnitude needs a quiet run. Inspecting
`objdump -dr` on the optimized whole-module SymbolLayout objects showed
131 instructions in the original FTLS multiplier, including 21 stack
loads and stores, versus 30 instructions in stock Swift. FTLS emitted
negative and oversized shift paths inside an eight-step countdown.
Tracking literal induction bounds, sharing registers between disjoint
temporaries and emitting operations directly on their registers reduced
the same function to 62 instructions with no stack accesses. Counts are
static and include trap paths. Checked products and array helper calls
remain candidates for further work.

### Bounded products and array updates

The next optimization treats a checked product like a wrapping one
only when its operands are nonnegative and the product of their upper
bounds fits in the result type. Bounds come from unsigned types,
nonnegative literals, masks and integer conversions. The pass uses
refined bounds only for single-definition locals. For the QR multiplier,
a masked bit times a widened byte fits. The shifted accumulator times
285 still has its overflow check.

On Nimbus Linux ARM64, the optimized SymbolLayout object emitted 58
instructions for multiply, down from 62. Disassembly of remainder shows
a byte read from divisor and one consuming XOR call for the result
update. Previously that update required a read and a write. This
removes one runtime call per iteration of the 22,320 inner data steps
in a sweep. These are code generation observations, with no runtime
speed claim. All four cross-linked variants produced the same checksum
and 465 bytes on the pinned Visor input.

### Storybook stacks, grids and shapes

With FTLS `b101a8269171247d90beb37747ddeb48c8b6d5c5` and the same
Isomer pin (`66fcdc2fdf8b26561874a2d35164efa8038107ed`), the two
uncached FTLS workers supplied 17 linked definitions spanning 241 lines
in four original files. This includes the 14 declarations from the
[previous run](#storybook-at-isomer-66fcdc2) and these three getters.

| Story | Original declaration | Source |
|---|---|---|
| layout.stacks | StacksStory.body | stories/Layout.swift 52–70 |
| layout.grid | GridStory.body | stories/Layout.swift 124–149 |
| shapes.basic | BasicShapesStory.body | stories/Shapes.swift 64–74 |

The stock overlay reran SwiftCompile for the predicate library,
Storybook and the headless application. The mixed build still uses
stock Swift for the witnesses, Isomer view adapter and entry point.

All six uncached Bazel test targets passed in both configurations.
Following the same procedure for the fourteen stories produced 28 first
and 56 later reply pairs. Every pair matched with no within-story
variation. Grid included the three column headings and all planet rows,
and Stacks included the alignment labels. Shapes exposed its heading,
source listing and Result label. The headless replies do not establish
shape geometry, color, frame positions or pixel equality. This run
shared the host with CI and provides no performance measurements.

### Storybook geometry

FTLS `08d2a9b2c43ce91a6a515a3373bbc85e02ff65a2` on the same Isomer
revision used the [layout probe](Applications.md#compare-storybook-geometry)
on Nimbus Linux ARM64. Two uncached mixed FTLS workers ran. Both builds
ran the local SwiftCompile for the containing Storybook library.
All 810 stock and mixed item pairs matched in order, including every
reported frame, label, kind, identifier, layer and depth. The count
includes surrounding application UI, especially the wider sidebar.

| Story | Items at 390 × 844 | Items at 768 × 1024 | Additional checks |
|---|---:|---:|---|
| layout.grid | 21 | 257 | All twelve text frames, column alignment and row order |
| layout.stacks | 16 | 252 | Both alignment labels and five filled shapes |
| shapes.basic | 14 | 250 | Five filled shapes, including the ellipse path |

Each of the four grid rows had left edges at 35.75, 117.20 and
179.95 points in the smaller window, and 356.75, 438.20 and 500.95
in the larger window. The probe used exact equality before rounding
the displayed values. The type-erased rows preserved shared column
alignment here. The purple circle in Stacks was inset six points from
the trailing and bottom edges of the 140 × 80 rounded rectangle at
both widths. The two builds also agreed on the reported fill RGBA,
including the rectangle's 0.25 alpha. This comparison observes the
headless layout tree before rasterization. It cannot verify pixels,
clipping in a graphical renderer or view identity across edits.

### Visor client and interface helpers

The Visor overlay at the [same pin](#visor-at-158df38) extracts seven
additional functions. Each has a direct call in
`//ftls_extracted:ExtractionTests` in the `extractedFunctions` test.
Use the full seven-manifest [headless check](Applications.md#timing-and-checking-a-linked-application)
with `--paths`. The test inputs below establish which paths are exercised
independently of the chat fixture.

| Module | File and lines | Function | Direct test inputs |
|---|---|---|---|
| ClientHelpers | AgentServerConnection.swift 806–808 | retryDelay | Negative, zero, attempts 1–5 and Int.max |
| ClientHelpers | SavedDrafts.swift 12 | key | Unicode server and session key |
| ClientHelpers | RelayCourier.swift 96–97 | said | Empty and heap-backed nonempty reply |
| InterfaceHelpers | FolderPicker.swift 154–156 | join | Root directory and a path without a trailing slash |
| InterfaceHelpers | BackupSection.swift 69–74 | megabytes | Zero, one byte below 1 MiB, 1 and 1.5 MiB, 1 and 2.5 GiB |
| InterfaceHelpers | MigrationSheet.swift 103–108 | size | Same six byte counts |
| InterfaceHelpers | SubSessionList.swift 47–49 | line | Leading blank lines, Unicode text, newline only |

ClientHelpers covers six original lines in VisorClient. InterfaceHelpers
covers eighteen in VisorUI. The wrappers retain the original isolation,
access control and enclosing types and still compile with stock Swift.

FTLS `ff810f4bdf697f57bdeae3d70dbc0f6bd71b34ef` and Visor
`158df38166e31433bd1bf235f0cb855191659a2c` passed the paired headless
check on Nimbus Linux ARM64. Starting with a clean checkout, apply
`ApplicationOverlay visor --paths` and run the build and tests in the
[Visor mixed implementation](#visor-mixed-implementation) section in
both configurations. The stock overlay compiled five extracted function
libraries with SwiftCompile and kept the enum bodies in their host
modules. It ran zero FTLSCompile actions. The mixed app ran seven
uncached FTLSCompile worker actions and seven SwiftCompileModuleInterface
actions. Stock Swift compiled the three host modules on both sides.

| Original module | Files contributing | Linked declarations | Lines in original ranges |
|---|---:|---:|---:|
| VisorProtocol | 11 | 19 | 128 |
| VisorClient | 4 | 4 | 13 |
| VisorUI | 5 | 14 | 81 |
| Total | 20 | 37 | 222 |

The source map matched 37 original declarations to symbols in the mixed
executable. Four generated TextHelpers definitions are excluded. All
seven new helper symbols were also present in the mixed ExtractionTests
binary. Both configurations passed the uncached feature-map suites
(53 tests and 28 chat tests) and all three extraction tests. With
`fixture=snapshot fixture.screen=chat`, five first responses and twenty
follow-ups matched as complete JSON objects. Every reply contained
“Offline sync”. A second capture alongside the tests also matched and
is excluded from the pair count. The previous intermittent startup
variation remains possible. This run shared the host with CI and
provides correctness evidence only.
