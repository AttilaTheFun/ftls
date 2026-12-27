# Headless application results

The initial FTLS path runs as an explicit part of a Swift build. Stock
Swift builds the entry point, framework imports, untouched app sources,
metadata, witnesses and runtime adapters. Bazel's execution log identifies
the compiler for each selected implementation. The app is linked by the
normal host toolchain. The coverage figures below exclude declarations,
generated wrappers, adapters and tests compiled by stock Swift.

## Method

Nimbus Linux ARM64, local/ci:24, 8 vCPUs and 16 GiB. Swift 6.4.2.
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

Of the 889 probes, 13 produced candidate exports. The scanner attempts independent
functions, enum declarations and direct View conformers. It can identify
empty functions that contribute no behavior and miss functions requiring
peer declarations. Six Visor results are empty fixture or service methods.
In Storybook six of 158 declaration probes produced exports. The seventh
tested implementation, isIdent, needs isIdentStart in the same module.
