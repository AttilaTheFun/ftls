# Application compatibility

See [headless results](HeadlessResults.md) for measured coverage and timings.
The [Visor target inventory](VisorTargets.md) lists application and library
dependencies and counts the configured headless inputs.
In Isomer examples keep Bazel's generated symlinks outside the checkout.
Use `--symlink_prefix=/` from the first build and substitute the path
from `bazel info bazel-bin` for bazel-bin in the examples.

The optional Reference package contains a source inventory tool. Run it
on the ordered Swift inputs of one target, including generated files.
For example, from the FTLS root on a Linux build machine:

```sh
swift run --package-path Reference Compatibility --module Examples Examples/*.swift
swift run --package-path Reference Compatibility --module Examples --json --target wasm Examples/*.swift
```

The tool independently counts SwiftSyntax nodes and tries FTLS compilation.
The default is Fast. Use `--type-checking explicit` or
`--type-checking compatible --inference-limit 256` to compare the same
inputs with a different profile. The optional limit applies only to
Compatible and ranges from 1 through 100000. The same settings apply to
isolated files, the combined module and isolated declarations. The tool
records the first diagnostic for each file and for the combined module. A standalone failure may just mean
a dependency lives in another file. Conversely, two files that compile
alone may conflict when compiled together. Use `--require-build` for a
nonzero exit if the combined module fails.

Counts include every conditional branch before macro expansion. Lines
are physical LF-delimited lines including comments and blank lines.
Functions are explicit `func` declarations including local functions,
excluding accessors, closures and initializers. Initializers have their
own count. Attributes are counted by spelling since only the declaring
module can distinguish macros from property wrappers. Syntax counts
measure prevalence. Compiler errors are counted separately. In particular a
struct or an array literal need not fail. The tool records syntax errors
reported by SwiftSyntax even if FTLS accepts the source.

For ARM64 use `--declarations` to search within files that fail early.
The scanner traverses the same parsed SwiftSyntax tree, lifts each
unattributed function with a body into public scope, tries enums with
members and submits direct View conformers to the restricted builder
parser. It reports exported symbols or the first diagnostic mapped back
to the original file. This deliberately loses enclosing scopes, imports
and peer declarations. A method can fail for a missing member, or appear
to succeed when shadowing in the original context would change its
meaning. The enum and view modes still require host declarations.
Results can overlap, for example a method inside a probed enum.
With `--declarations --json`, `firstDeclarationErrors` counts failed
declaration probes grouped by diagnostic message. Compare this with
`inventory.firstErrors`, which counts only the first error per file.

For map, flatMap, compactMap, filter, contains and allSatisfy, the syntax
counts distinguish a trailing closure, a parenthesized closure argument
and a key path passed directly to the method. These counters include
custom methods with the same spelling. They overlap the general closure
and key path counts. Only a compiler probe checks the receiver type.

A successful compile probe alone does not establish application coverage.
Count only implementations that were emitted by FTLS and linked into the
tested application. Track library declarations, generated source and
official Swift modules separately.

For FTLS phase measurements add `--@ftls//Toolchain:timings` to both
the initial build and subsequent edits. Each executed FTLSCompile action
prints its compiler metrics as JSON. Use Bazel's action heading to identify
the module. Cached action output can replay earlier timings, so check
the execution log for actual worker runs. This option leaves timing
data out of the object, interface and coverage manifest.

## Profile comparison on application sources

On Nimbus Linux ARM64, FTLS `fa0176452705d195abedddffd1b56f71ca69e848`
scanned Isomer `66fcdc2fdf8b26561874a2d35164efa8038107ed` and Visor
`158df38166e31433bd1bf235f0cb855191659a2c`. This scan uses **tracked
source files** from the directories below. It excludes generated inputs
such as StorySnippets. The last three columns count isolated probes that
produced at least one exported symbol.

| Source group | Files | Lines | Probes | Explicit | Fast | Compatible (256) |
|---|---:|---:|---:|---:|---:|---:|
| Storybook | 19 | 3,930 | 158 | 17 | 17 | 17 |
| VisorProtocol | 123 | 5,185 | 134 | 5 | 8 | 8 |
| VisorClient | 67 | 8,232 | 474 | 8 | 8 | 8 |
| VisorUI | 101 | 8,042 | 254 | 4 | 9 | 9 |
| Total | 310 | 25,389 | 1,020 | 34 | 42 | 42 |

The same 42 probes succeeded with Fast and Compatible. No whole file
or combined group emitted code in these standalone checks. The probe
counts differ from [linked coverage](HeadlessResults.md) because a
probe may lose a required peer or produce several symbols. A successful
candidate can also be absent from the overlay.

Rerunning those 1,020 probes with FTLS
`b56e7be74cde27a3608e695557412081a2208b1c` on the same revisions
increased the VisorProtocol counts to 6, 9 and 9. The other groups
kept their counts. Totals are now **35 Explicit, 43 Fast and 43
Compatible**. PushKind emitted three symbols in all three profiles.
The [standalone comparison](#standalone-pushkind-comparison) below
also exercised them against Swift.

At `7c772c82542978edf2b558ec0bbf75d9de5b5483` the same scan
identified one more VisorClient enum. VisorClient now has 9 successful
probes in every profile, bringing totals to **36 Explicit, 44 Fast and
44 Compatible**. The [connection state comparison](#standalone-connection-state-comparison)
checks the two exported getters at runtime. Neither change modifies
the app overlays.

The Fast diagnostics point to specific next steps. Of 81 Storybook
probes that reported `expected 'var'`, 53 stopped at `@State`. Of 214
VisorClient probes reporting `expected '{'`, 203 stopped at `async`.
These counts use the token at each diagnostic's original file and
offset. A single unsupported construct can hide later errors.

VisorProtocol contained 62 key paths, including 29 immediate arguments to
map and 26 to compactMap. All 26 compactMap sites used
`compactMap(\.string)`. FTLS can now produce a String array, but
these sites still need the source array of JSON values and a typed
projection of its optional String payload.

To reproduce, build `Compatibility` with `swift build --package-path
Reference --product Compatibility` in FTLS. Set `tool` to the absolute
path of `Reference/.build/debug/Compatibility`. In the Visor checkout run

```sh
for profile in explicit fast compatible; do
    git ls-files -z -- ':(glob)libraries/visor_protocol/Sources/**/*.swift' |
        xargs -0 "$tool" --module VisorProtocol --type-checking "$profile" \
            --declarations --json > "/tmp/VisorProtocol-$profile.json"
done
```

Repeat for VisorClient and VisorUI with `visor_client` and `visor_ui`
in the same path pattern. From the Isomer root, use module Storybook and
the two paths `':(glob)examples/isomer/storybook/**/*.swift'` and
`shared/swift_highlighter/SwiftHighlighter.swift` in the same invocation.
Each file list must fit in a single process invocation. For a larger
target use the action graph input described below.

## Native driver

The native driver accepts an ARM64 module action. For example, in a
scratch directory containing two library sources, on ARM64 Linux:

```sh
swiftc_ftls -target aarch64-unknown-linux-gnu -module-name Numbers \
  -parse-as-library -incremental -emit-module-path Numbers.ftlsmodule \
  -emit-module-interface-path Numbers.swiftinterface \
  --ftls-manifest Numbers.json -c A.swift B.swift -o Numbers.o
```

Here `swiftc_ftls` names the FTLS swiftc executable. Its regular Wasm,
link and server options remain available outside module actions. Paths
can also come from a newline-delimited `-filelist` and shell-quoted
`@response` files. Output maps accept `object` and `dependencies` keys
under either the empty module key or each input path. Per-source
objects keep cross-file calls as undefined relocations. Dependencies
conservatively include all sources and provided interfaces.

Native actions already treat the inputs as library sources and check the
whole module together. The flags `-parse-as-library`, `-wmo` and
`-whole-module-optimization` have no additional effect. Use `-O` to enable
optimization and the output map to choose how objects are split. FTLS
currently emits only errors, so `-warnings-as-errors` has no effect.

The driver emits versioned FTLS metadata for `--ftls-import` and `-I`.
The latter loads every .ftlsmodule in search order with the first
filename winning. Prefer named inputs in hermetic builds. Swift imports
are file scoped. For an explicitly imported module use a free function
either unqualified or as `Numbers.scale(x, plus: y)`. Qualify the call
when two imported modules supply the same name. A local value or nominal
type shadows a module of the same name. This does not add namespaced
access to SDK APIs or nested types. Public free functions can pass supported scalars and, with the runtime
enabled, String and selected Array types in registers. Linux ARM64
also supports [string dictionaries and namespace constants](Architecture.md#namespace-constants-and-string-dictionaries-on-linux-arm64).
Stock Swift can import a .swiftinterface or
compile the declarations from `--ftls-declarations` alongside a client.
Symbols use an explicit Swift calling convention via @_silgen_name.
The interface carries no bodies. Both approaches require linking the
FTLS object. Binary .swiftmodule and .swiftdeps outputs are rejected.

`--persistent_worker` takes one Bazel JSON WorkRequest per line. With
`-incremental` the worker retains up to eight recently used module
sessions and rechecks file contents on every request. It evicts the
least recently used sessions when their combined source and imported
interface inputs exceed 2 MiB. A larger module occupies the cache alone.
This budget estimates retained work and does not bound process RSS.
A request without `-incremental` uses a fresh session. A failed build
discards the session it was updating. Other modules remain cached.
The worker also caches 16 parsed command lines, each up to 1,024 arguments
and 64 KiB. Response files are expanded every time. Paths are compared as
UTF-8 bytes. Output plans and filesystem checks run again on every request. `--timings` reports FTLS phase
metrics in the worker reply or on standard error. With `-typecheck`,
the worker stops after semantic checking and typed IR construction.
It skips the value optimizer, machine code generation and linking. A
requested manifest lists declarations and symbols without object paths.
A successful check cannot establish that a backend supports the program.

The same path is available as `try session.typeCheck(for: target)`.
A repeated check can reuse the same result. After a body edit the
session reruns plugins and checks changed bodies. Declaration changes
invalidate all body checks. A subsequent compile reuses parsed files,
with a separate cache for emitted code and inlining dependencies.

## Selecting the implementation compiler

```sh
bazel test //Tests/Toolchain:ToolchainTests --nocache_test_results
bazel test //Tests/Toolchain:ToolchainTests --//Toolchain:enabled --strategy=FTLSCompile=worker --nocache_test_results
bazel aquery 'mnemonic("FTLSCompile", deps(//Tests/Toolchain:ToolchainTests))' --//Toolchain:enabled --include_param_files
```

Use `ftls_swift_library` from `@ftls//Toolchain:defs.bzl` in a consuming
module and select it with `--@ftls//Toolchain:enabled`. Without the flag,
each library is a stock swift_library. With it, Bazel resolves the ARM64
FTLS toolchain and executes FTLSCompile on the original sources. The
rules_swift swift_import rule compiles the generated .swiftinterface
with the host toolchain for downstream consumers. The FTLS object is
linked via cc_library. Existing swift_library and swift_binary targets
remain with their configured Swift toolchain. An unsupported implementation
fails the build. The flag does not globally replace rules_swift's toolchain.

For each opted-in library `X`, use `:X_metadata` as an input to another
FTLS target's `imports` alongside `:X` in its `deps`. The `:X_manifest`
output group file records ownership. Query the tested target's dependency
graph before building these auxiliary targets separately, since requesting
the manifest itself runs FTLS even when the consuming graph is stock.

Each `ftls_swift_library` can set `type_checking` to `"explicit"`,
`"fast"` (the Bazel default) or `"compatible"`. With Compatible,
`inference_limit` sets the maximum number of overload alternatives
visited per function, from 1 to 100000, default 256. These settings
affect only FTLS actions. Worker caches separate modules by profile
and limit. The manifest identifies the profile.

### Calling a dependency built by stock Swift

For an official `swift_library` whose public API is in the supported
free-function subset, enable `swift.emit_swiftinterface` and
`swift.enable_library_evolution` on that target. Pass its label once in
`stock_deps` on the consuming `ftls_swift_library`. The dependency builds
with the configured Swift toolchain and links in both configurations.
The implementation source still needs an explicit Swift import.

```starlark
swift_library(
    name = "HostUnits",
    srcs = ["HostUnits.swift"],
    features = ["swift.enable_v6", "swift.enable_library_evolution", "swift.emit_swiftinterface"],
    module_name = "HostUnits",
)

ftls_swift_library(
    name = "Measurements",
    srcs = ["Measurements.swift", "Units.swift"],
    module_name = "Measurements",
    runtime = True,
    stock_deps = [":HostUnits"],
)
```

In mixed mode the compile action reads only the direct public text
interface from the dependency's SwiftInfo. The dependency's body and
object are absent from FTLSCompile inputs. The linker still needs the
stock implementation. Bazel analysis fails for a missing interface or
an ambiguous direct module. FTLS rejects unsupported public declarations
even when the caller would use only a subset of the API. Binary
swiftmodule parsing and transitive re-exports remain unsupported.

## Compiling all of VisorProtocol

For the 135-file module use a disposable checkout at
`a382febf8c9dd18020d855c6acbb7d0dacce948a`. The source tree is
`b55c769ada6abea39acf24945fc0b3e8cd45224c`. Capture the stock
build and test results before applying the overlay. On Linux ARM64
use these targets for each run, omitting the overlay command for
stock. Run the overlay command from the FTLS root.

```sh
swift run --package-path Reference ApplicationOverlay visor --whole-protocol \
  --mixed-services --mixed-client --mixed-cache --mixed-ui \
  --checkout "$VISOR" --ftls "$PWD" --apply
cd "$VISOR"
git diff --exit-code -- '*.swift'
bazel --batch test --config=headless --jobs=4 --local_resources=memory=12000 \
  --lockfile_mode=off --symlink_prefix=/ --strategy=FTLSCompile=worker \
  --nobuild_tests_only --nocache_test_results --test_output=errors \
  //applications/visor_headless //tests/visor_client_proto_tests \
  //tests/message_cache_tests //tests/feature_map_tests \
  //tests/feature_map_tests:feature_map_chat_tests
```

On this pin the overlay requests Swift 5 mode for VisorProtocol,
matching the Linux stock action. The four mixed libraries also use
Swift 5 mode. VisorClient includes `SessionStarting.swift` among
its six FTLS sources. The overlay changes only the root module
configuration and the five library BUILD files. For the audit, include
`CppLink`, `SwiftCompile.*`, `SwiftMixed.*` and `FTLSCompile` in
the action query. Trace the object to the executable and the interface
to both MessageCache Swift actions. Check for any other protocol
implementation and account separately for Swift's import of the
generated interface.

### Earlier 123-file overlay

Use a clean, disposable
checkout of Visor at `e9b66cf2ae4278640605328dca39d8d7459c1d3e`.
The tree at `libraries/visor_protocol/Sources` is
`12dbeca2cb54ff2c8362c3a2f93bf27b0392a62a` (123 Swift files).
Set `VISOR` to the absolute checkout path. From the FTLS root on Linux arm64
run the following after recording a stock build in a separate checkout.

```sh
swift build --package-path Reference --product Compatibility
audit="$PWD/Reference/.build/debug/Compatibility"
swift run --package-path Reference ApplicationOverlay visor --whole-protocol \
  --checkout "$VISOR" --ftls "$PWD" --apply
cd "$VISOR"
git diff --exit-code -- libraries/visor_protocol/Sources
bazel build --config=headless --strategy=FTLSCompile=worker \
  //applications/visor_headless //libraries/visor_protocol:visor_protocol_manifest
bazel test --config=headless --strategy=FTLSCompile=worker \
  //tests/visor_client_proto_tests //tests/feature_map_tests
bazel aquery --config=headless --include_param_files --include_artifacts --output=jsonproto \
  'mnemonic("FTLSCompile|SwiftCompile.*", deps(//applications/visor_headless))' > /tmp/actions.json
"$audit" --module VisorProtocol --actions /tmp/actions.json --audit-ftls VisorClient \
  --manifest "$(bazel info bazel-bin)/libraries/visor_protocol/visor_protocol_native/VisorProtocol.json" \
  libraries/visor_protocol/Sources/*.swift
```

The audit checks the planned FTLS inputs against the original paths,
looks for a second implementation, and traces the interface to VisorClient.
The worker manifest also records source order, profile and object. The
feature-map suite launches the linked app and drives it through Isomer.

Only `MODULE.bazel` and `libraries/visor_protocol/BUILD.bazel` change.
The rule sends the original source glob to one FTLS action in Compatible
mode with runtime support. There is no implementation selector, source
extraction or stock implementation target for this module. The consumer
uses rules_swift's `swift_import` with a binary module serialized
from the generated interface. Official Swift still builds dependencies, the FTLS
runtime and the rest of Visor.

For the stock control, build `//applications/visor_headless` and run
the same two test targets with `--config=headless` in a fresh checkout
of that commit. Omit the overlay, FTLS strategy and manifest. The separate
`//tests/visor_client_tests` target is a macOS XCTest bundle and does
not run on Linux.

This verifies the ABI exercised by this client on Linux ARM64. The
generated interface imports FoundationEssentials, which Swift warns
was built without library evolution support. Repeat the client checks
when changing toolchains.

### Whole VisorServices

Use a fresh pinned Linux ARM64 checkout. The whole-module overlay
replaces the headless rule and keeps the portable native source group.

```sh
swift run --package-path Reference ApplicationOverlay visor --whole-protocol \
  --whole-services --checkout "$VISOR" --ftls "$PWD" --apply
cd "$VISOR"
git diff --exit-code -- libraries/visor_protocol/Sources libraries/visor_services/Sources
bazel build --config=headless --strategy=FTLSCompile=worker \
  //applications/visor_headless //libraries/visor_protocol:visor_protocol_manifest \
  //libraries/visor_services:visor_services_manifest
bazel test --config=headless --strategy=FTLSCompile=worker \
  //tests/visor_client_proto_tests //tests/feature_map_tests
```

The FTLS action takes all 20 original VisorServices sources. On Linux,
`ftls_native_library` uses `SwiftCompileFTLSInterface` for SDK-only
modules. Check that the registered frontend reads the FTLS interface
in the target's original Swift mode. Forcing library evolution here
would change the required symbols in a downstream protocol conformer.
The frontend still emits the binary module.

Audit the actual executable link inputs. Each complete module must
contribute its one FTLS object and no other implementation object
or archive. Trace the call from App to `installVisorServices` and the
service accessors referenced by VisorStore. Compare the stock and
mixed test identities and the phases of each headless screen.
See [the checked build](../Progress.md#all-visorservices-implementations-on-ftls).

The Linux action publishes only the binary module. Inspect the
outputs of `bazel aquery --config=headless 'mnemonic("SwiftCompileFTLSInterface", //libraries/visor_services:visor_services_module)'`
in the overlaid checkout. A private temporary directory holds SDK
modules during the invocation.

### Sign-in first replies

For the pinned `a382febf` sign-in-code fixture, keep the first
complete `ls` reply and continue until the first sign-in alert.
Pass the complete ordered sequence for one process to the checker.
It requires Linux, jq and sha256sum.

```sh
swift Tools/VisorSignIn.swift first.json second.json
```

Use just the first file if it already shows the alert. Every earlier
reply must match the known underlying chat. The final reply must
match the full alert, including all controls. The checker compares
SHA-256 digests after sorting JSON keys with `jq -eS .`. Preserve
the original first-read comparison regardless of this check.

### VisorServices with explicit primary files

On the same pinned Linux ARM64 checkout, add `--mixed-services` to
the `--whole-protocol` overlay. This also replaces the VisorServices
BUILD rule for the headless target. The portable native source group
remains available. The overlay is specific to Linux. Use a separate
checkout for Apple builds.

```sh
swift build --package-path Reference --product Compatibility
audit="$PWD/Reference/.build/debug/Compatibility"
swift run --package-path Reference ApplicationOverlay visor --whole-protocol \
  --mixed-services --checkout "$VISOR" --ftls "$PWD" --apply
cd "$VISOR"
git diff --exit-code -- libraries/visor_protocol/Sources libraries/visor_services/Sources
bazel build --config=headless --strategy=FTLSCompile=worker \
  //applications/visor_headless //libraries/visor_protocol:visor_protocol_manifest \
  //libraries/visor_services:visor_services_manifest
bazel test --config=headless --strategy=FTLSCompile=worker \
  //tests/visor_client_proto_tests //tests/feature_map_tests
bazel aquery --config=headless --include_param_files --include_artifacts --output=jsonproto \
  'mnemonic("FTLSCompile|SwiftCompile.*|SwiftMixed.*", deps(//applications/visor_headless))' >/tmp/actions.json
bin="$(bazel info --config=headless bazel-bin)"
set --
for path in libraries/visor_services/Sources/*.swift
do
    case "$path" in
        */NotificationTarget.swift|*/VisorDictationDownload.swift|*/VisorDictationReadiness.swift|\
        */VisorDictationRefused.swift|*/VisorDictationResult.swift|*/VisorDictationService.swift|\
        */VisorHTTPService.swift|*/VisorLaunchSettings.swift|*/VisorMicrophone.swift|*/VisorNetworkService.swift|\
        */VisorNotificationHandler.swift|*/VisorNotificationID.swift|*/VisorNotificationService.swift|\
        */VisorSSHHop.swift|*/VisorSSHService.swift|*/VisorSettingsService.swift|*/VisorSocketService.swift|*/VisorTextCleanup.swift|*/VisorWidgetService.swift)
            set -- "$@" "$path" ;;
        *) set -- "$@" --stock-primary "$path" ;;
    esac
done
"$audit" --module VisorServices --actions /tmp/actions.json --audit-ftls VisorClient \
  --manifest "$bin/libraries/visor_services/visor_services_native/VisorServices.json" "$@"
```

`ftls_mixed_library` takes two disjoint lists with unique basenames.
Set `swift_version` explicitly to the original target's language mode
(`"5"` or `"6"`). The rule requires this argument. It controls both
stock actions and the FTLS textual interface. Check all three action
arguments against the original `SwiftCompile` action. The FTLS driver
accepts either mode for the supported native subset. A standalone
invocation without `-swift-version` continues to emit a Swift 6 header.
FTLS emits one object for eight value files, ten protocol files and
one final class.
For `VisorLaunchSettings`, compare the key list and prefix with a stock
build. Check that `values(in:prefix:)` filters unknown keys, skips empty
values and accepts the unprefixed names when the caller passes `""`.
`VisorDictationService`, `VisorMicrophone`, `VisorNetworkService` and
`VisorWidgetService` supply descriptors and requirement tables.
Count these four files separately because they supply no method bodies.
The fifth, `VisorNotificationService`, also supplies the default
`registerForRemoteNotifications()` entry point. Check that symbol in
the executable. To exercise it, link a client with one conformer that
inherits the default and another that implements the requirement.
The sixth, `VisorTextCleanup`, supplies both a protocol descriptor
and the implementation of `VisorCleanupCheck.accepts(_:for:)`.
Check the acceptance threshold on both sides of the crossover
between a fixed 40-character allowance and a 30 percent allowance.
The seventh, `VisorSocketService`, supplies both default getters and
the two-argument `open` implementation. Check calls through a protocol
value with a conformer that supplies only the single-argument overload.
The default must return that witness's result. Check another conformer
that overrides the two-argument overload and one getter while
inheriting the other.
The eighth, `VisorSettingsService`, supplies two default witnesses
and the two kept-value helpers. Compare both a conformer using the
defaults and a conformer overriding the secret operations. Trace the
writes, including a failed readback. A failed migration must preserve
the earlier plain setting.
The ninth, `VisorSSHService`, declares two protocols and a String
payload Error enum. Its source has no function bodies. Verify its
synthesized equality and conformance definitions against the stock
executable, then trace the stock caller's relocation to the enum
metadata in the FTLS object. Count that file separately from files
which supply only descriptors.
The tenth, `VisorHTTPService`, supplies four defaults. Trace the
stock OfflineHTTPService relocations to all four methods and the
async function descriptor. Check both the entry point and its
descriptor in the linked binary. Exercise suspension and cancellation
with a separate witness that can hold and resume the request.
For `VisorNotificationHandler`, trace the stock VisorStore references
to the shared instance and the onOpen setter. Compare the non-private
definitions with the stock object and check that the private pending
storage is hidden. Run the observer fixture in both optimization modes.
The registered Swift frontend sees all 20 files. Its code generation
action selects only VisorHost with `-primary-file`. A separate action writes
the complete binary Swift module, which rules_swift exposes via
`swift_import`. All types keep their VisorServices module name. A client
cannot import the partial interface in place of the full module.

For an isolated callback check, compile a client against both a stock
module and a module built from the FTLS textual interface. Use the
original language mode for each. In Swift 6, global-actor isolation
implies sendability for these closure types. With mixed language modes,
a protocol conformance or a swap through a writable property can fail
even when the callback's source spelling is identical.

The audit checks the FTLS inputs and manifest, the exact primary list,
the inputs of both official actions and the module dependency to
VisorClient. The link and headless tests are separate evidence. Official
Swift still reads and checks declarations from the FTLS sources, which
limits potential build savings. The FTLS partition must compile on
its own. A refusal fails the build.

### Async witness forwarding

The remaining callback case at `a382febf` is a main-actor function forwarding
two escaping callbacks to an async throwing requirement. The stock
reference uses the unchanged VisorMicrophone protocol. Compare reference
counts with the same forwarding source compiled by stock Swift. Check
normal completion, error, cancellation before entry and during suspension,
two simultaneous calls resumed in reverse order and a detached caller.
Verify that the client references the async descriptor even under
optimization. Cross-module optimization can remove the call.

The private handoff for this pin retains the design in
`ftls-async-forwarding-01.md`, the direct control in
`ftls-visor-a382febf-witnesses/StockControl` and the forwarding reference in
`ftls-visor-a382febf-census/StockForward`. Stock Swift compiled the
asynchronous bodies in both controls.

### VisorClient with package dependencies

For this extension alone, use a disposable checkout at
`77c7f89ea209a24296f7d2c0de771d211fdb4ba3`. VisorProtocol and
VisorServices have the same source trees as the prior pin. The new
option also splits the original VisorClient files. Its stock partition
imports SwiftUI, MessageCache, VisorProtocol and VisorServices. The
`deps` argument propagates transitive Swift modules, required plugins,
Clang module maps and headers to both official actions and preserves
the link dependencies. The official frontend uses Swift 5 language
mode here, as in the pinned Linux build. The five FTLS files import
no dependencies. They rely on the FTLS runtime for managed values.

```sh
swift build --package-path Reference --product Compatibility
audit="$PWD/Reference/.build/debug/Compatibility"
swift run --package-path Reference ApplicationOverlay visor --whole-protocol \
  --mixed-services --mixed-client --checkout "$VISOR" --ftls "$PWD" --apply
cd "$VISOR"
git diff --exit-code -- libraries/visor_protocol/Sources libraries/visor_services/Sources libraries/visor_client/Sources
bazel build --config=headless --strategy=FTLSCompile=worker \
  //applications/visor_headless //libraries/visor_protocol:visor_protocol_manifest \
  //libraries/visor_services:visor_services_manifest //libraries/visor_client:visor_client_manifest
bazel test --config=headless --strategy=FTLSCompile=worker \
  //tests/visor_client_proto_tests //tests/feature_map_tests
bazel aquery --config=headless --include_param_files --include_artifacts --output=jsonproto \
  'mnemonic("FTLSCompile|SwiftCompile.*|SwiftMixed.*", deps(//applications/visor_headless))' >/tmp/actions.json
bin="$(bazel info --config=headless bazel-bin)"
set --
for path in libraries/visor_client/Sources/*.swift
do
    case "$path" in
        */DictatedText.swift|*/SearchHit.swift|*/ServerIdentity.swift|*/StartChoice.swift|*/VisorAppearance.swift)
            set -- "$@" "$path" ;;
        *) set -- "$@" --stock-primary "$path" ;;
    esac
done
"$audit" --module VisorClient --actions /tmp/actions.json --audit-ftls VisorUI \
  --manifest "$bin/libraries/visor_client/visor_client_native/VisorClient.json" "$@"
```

The protocol and service audits above also work on this graph. With a
mixed consumer, the dependency must reach both its primary compile and
the separate Swift module action. Check the linked application and
tests separately. These audits establish source ownership and module
inputs only.

### VisorPasteboard

For the [VisorPasteboard build](../Progress.md#linked-visorpasteboard)
use the Linux ARM64 checkout at `a382febf`. Supply these flags on top
of the stock workspace with the same configuration as the service check.

```sh
swift run --package-path Reference ApplicationOverlay visor \
  --whole-protocol --whole-services --whole-pasteboard \
  --mixed-client --mixed-cache --mixed-ui --checkout "$VISOR" --ftls "$PWD" --apply
```

The original Linux selection still points at the Isomer pasteboard.
Check that the action for `libraries/visor_pasteboard_isomer/Pasteboard.swift`
takes the graph and the sources and module outputs of Isomer and its
single re-exported dependency. The graph must identify the same configured
outputs as the producer actions. Neither a module alias nor an implicit
lookup on a search path supplies this edge.

Find the FTLS object on the final link line and check that no stock
Pasteboard primary remains. Compare the seven definitions from
`nm --defined-only` against stock and the mixed executable. They are
the type metadata, its accessor and nominal descriptor, plus the getter,
setter, modify coroutine and property descriptor for `Pasteboard.string`.
Use `readelf -Wr` on the nine stock callers. ConnectForm and
SignInCodeSheet call the getter. ArchivedList, ComputerSettingsForm,
ConnectionCodeSection, DeviceKeySection, ProjectSettingsView,
SessionInspector and VisorRootView call the setter. These checks identify
linked code. The headless test does not exercise a system clipboard.

### Transcript entries in VisorClient

Use the [VisorPasteboard overlay](#visorpasteboard) above. In the
VisorClient action check for `TranscriptEntry+ToolCall.swift` and
the interface from VisorProtocol. The link must have no stock primary
for this extension. Run `readelf -Ws` on the FTLS object to check
the global hidden definition of `TranscriptEntry.isToolCall`. In
`AgentServerConnection+Earlier.swift.o`, check `readelf -Wr` for
one AArch64 call and one absolute 64-bit key-path reference to the
getter. Stock also emits a property descriptor. Neither relocation
uses it. Compare calls with a stock client using both a direct read
and `allSatisfy(\.isToolCall)` for every role with empty and
nonempty text, activities and images.

### MessageCache and VisorUI

For the [SubSessionRoute build](../Progress.md#linked-subsessionroute)
use the MessageHit flags below. Check that SubSessionRoute.swift is
in the FTLS action with no separate primary in the mixed link. Match
all nine definitions under `$s7VisorUI15SubSessionRouteO` between the
original primary, FTLS object and mixed executable. In the mixed
VisorRootView object, `readelf -Wr` should show 29 references to
four of those symbols, with no `R_AARCH64_CALL26` to them.

For the [TrailingPane build](../Progress.md#linked-trailingpane)
use the MessageHit flags below. Check that the FTLS action includes
TrailingPane.swift and there is no separate primary for it in the
mixed link. Use `nm` to compare all nine definitions under
`$s7VisorUI12TrailingPaneO` in the stock primary, FTLS object and
mixed executable. Use `objdump -r` on EnvironmentValues+TrailingPane
and VisorRootView to check for references to the type descriptor,
metadata and Equatable conformance descriptor.

For the [OutlineMetrics build](../Progress.md#linked-outlinemetrics)
use the MessageHit flags below. Find OutlineMetrics.swift in the
VisorUI FTLS action and exclude a separate primary in the mixed
link. Count the addressor calls in ArchivedRow and VisorRootView.
In each final executable, use `nm` to find both `CGFloatVvpZ` symbols
under OutlineMetrics and `objdump -s` to read eight bytes at each
address. Expect `0000000000002040` for gap and `0000000000003040`
for glyph in the little-endian read-only data section.

For the [ThreadChange build](../Progress.md#linked-threadchange)
use the MessageHit flags below. Check that ThreadChange.swift occurs
in the VisorClient action and has no separate primary in the mixed
link. Inspect the stock AgentServerConnection references to the
initializer, type metadata and CustomStringConvertible conformance.
Check that the definitions come from VisorClient.o and appear in
the final executable. Compare first and settled inspector reads
separately, including the pending approval label.

For the [String.leftPadded build](../Progress.md#linked-string-leftpadded)
use the MessageHit flags below. Inspect String+LeftPadded.swift in
the VisorClient action. Expect one hidden definition and five call
relocations in stock primaries, four in ConnectionLog and one in
VisorAgentServer. Check both final executables and exclude a
separate primary for the extension from the mixed link.

For the [PlacedMessage build](../Progress.md#linked-placedmessage)
use the MessageHit flags below. The cache action now includes
PlacedMessage as its fifth source. Check its nominal descriptor
reference in MessageCache.swift.o and compare the definitions with
both executables. Check that the mixed link excludes a separate
PlacedMessage primary and a cache archive.

For the [AgentServerError build](../Progress.md#linked-agentservererror)
use the MessageHit flags below. Inspect the metadata and conformance
references from AgentServerConnection and AccountAuthenticator.
The first `inspector-container` control sends a single `{"cmd":"ls"}`
and hashes the complete response after `jq -eS .`. Keep the original
order of the reads. The stock and mixed controls each returned
`3d5fc4ee96652c4af03c7f5fd1ba9258c2ba101999812366ecf40b8338f24d77`
on all 24 starts. The initial mixed read
`193fc042e37ad4f18d5d84a0f2d51a9216e54ada81b7e037258b818cb27df67c`
is still unmatched in these controls.

For the [FolderListing build](../Progress.md#linked-folderlisting) use
the MessageHit flags below. Check the calls from FixtureAgentServer
in the mixed VisorClient action. Its reference to the default for
`exists` must resolve to the same weak hidden symbol as a stock
primary compiled in isolation. The app's strong symbol list alone
does not cover this default.

For the [MessageHit build](../Progress.md#linked-messagehit) at
`a382febf`, apply the whole protocol and services overlay with
`--mixed-client --mixed-cache --mixed-ui`. The cache action owns
SourceNode, SourceState, SyncState and MessageHit together.
Verify the MessageHit initializer calls in the stock MemoryStorage
and SQLiteStorage primary objects. Compare the FTLS definitions
with both executables. Reject a separate MessageHit object or a
cache archive in the mixed link. The older revisions below keep
the three-file cache selection.

For all 126 VisorProtocol files use a clean disposable checkout at
`9087f9d6393a58445e96975a73317c3e080135f8`. The earlier VisorClient pin
still selects 123 protocol files. The two extra flags are cumulative.
Stop at `--mixed-cache` to keep VisorUI entirely on official Swift.
Both modules keep Swift 5 language mode for their official Swift actions
on Linux.

```sh
swift build --package-path Reference --product Compatibility
audit="$PWD/Reference/.build/debug/Compatibility"
swift run --package-path Reference ApplicationOverlay visor --whole-protocol \
  --mixed-services --mixed-client --mixed-cache --mixed-ui \
  --checkout "$VISOR" --ftls "$PWD" --apply
cd "$VISOR"
git diff --exit-code -- 'libraries/*/Sources/*.swift'
bazel build --config=headless --strategy=FTLSCompile=worker \
  //applications/visor_headless //libraries/message_cache:message_cache_manifest \
  //libraries/visor_ui:visor_ui_manifest
bazel test --config=headless --strategy=FTLSCompile=worker \
  //tests/visor_client_proto_tests //tests/message_cache_tests \
  //tests/feature_map_tests //tests/feature_map_tests:feature_map_chat_tests
bazel aquery --config=headless --include_param_files --include_artifacts --output=jsonproto \
  'mnemonic("FTLSCompile|SwiftCompile.*|SwiftMixed.*", deps(//applications/visor_headless))' >/tmp/actions.json
bin="$(bazel info --config=headless bazel-bin)"
audit_partition() {
    module=$1
    folder=$2
    consumer=$3
    shift 3
    for path in "libraries/$folder"/Sources/*.swift
    do
        case "$path" in
            */message_cache/Sources/SourceNode.swift|*/message_cache/Sources/SourceState.swift|*/message_cache/Sources/SyncState.swift|*/visor_ui/Sources/SessionSelection.swift|*/visor_ui/Sources/String+Trimmed.swift)
                set -- "$@" "$path" ;;
            *) set -- "$@" --stock-primary "$path" ;;
        esac
    done
    "$audit" --module "$module" --actions /tmp/actions.json --audit-ftls "$consumer" \
      --manifest "$bin/libraries/$folder/${folder}_native/$module.json" "$@"
}
audit_partition MessageCache message_cache VisorClient
audit_partition VisorUI visor_ui VisorHeadless
```

The `imports` attribute supplies FTLS interfaces to the worker.
MessageCache receives VisorProtocol. VisorUI receives VisorProtocol and
the FTLS subset of VisorClient. These five files do not call any APIs
from those imports. VisorUI also lists AgentUI, NavigationUI and SwiftUI
in `mixed_imports`. Bazel checks the names against the Swift modules
available to the official frontend, including SwiftPM product groups.
The full module action checks the original Swift files. FTLS gets no
declarations from a name alone. The same limitation applies to the Linux
toolchain's Synchronization import. The audit compares the ordered paths
and mixed import names in the command line and worker receipt.

The String extension contributes an internal getter. Stock Swift
reads its declaration during module emission and calls the getter in
the FTLS object. Check the hidden definition and its linked symbol.

`SessionSelection` uses an internal synthesized initializer. Check its
hidden symbol in the object alongside the client link, since the
manifest lists source functions and omits synthesized methods.

```sh
ui="$bin/libraries/visor_ui/visor_ui_native/VisorUI.o"
getter='$sSS7VisorUIE7trimmedSSvg'
readelf -Ws "$ui" | awk -v sym="$getter" '$8 == sym && $4 == "FUNC" && $6 == "HIDDEN" && $7 != "UND" {n++} END {exit n != 1}'
nm --defined-only "$bin/applications/visor_headless/visor_headless" | grep -F "$getter"
readelf -Ws "$ui" | swift-demangle | grep 'VisorUI.SessionSelection.init('
nm "$bin/applications/visor_headless/visor_headless" | swift-demangle | grep -E 'VisorUI.SessionSelection.init|MessageCache.(SourceState|SourceNode|SyncState).init'
```

### Replaying VisorProtocol edits

From the FTLS root on Linux ARM64, point `VISOR` at the pinned checkout
above. No overlay is required. Keep the official Swift compiler on PATH.

```sh
swift build -j 4
.build/debug/Benchmarks visor --protocol-edits --driver .build/debug/swiftc \
  --sources "$VISOR/libraries/visor_protocol/Sources"
```

The replay copies all 123 files into a temporary directory. It changes
a function body, an initializer default and stored field order, then
introduces a type-checking error, repairs it and restores both files.
Each step sends a fresh request and an incremental request to the same
persistent FTLS worker. Successful requests must agree byte for byte
on the object, module metadata, Swift interface and worker manifest.
A new official Swift client imports each incremental result and checks
the changed values and field offset. The failed requests must produce
identical diagnostics and no artifacts. The last build must reproduce
the baseline. This checks compiler correctness without timing the edits
or invoking Bazel's scheduler.

### Testing the two placement enums in isolation

Use the same pinned checkout and an empty output directory. These two
files have no dependencies on the rest of VisorProtocol. This test
checks a small part of its public ABI. Keep the resulting interface out
of the full application's import paths.

```sh
swift build --product swiftc
compiler="$PWD/.build/debug/swiftc"
runtime="$PWD/Sources/FTLSRuntime"
sources="$VISOR/libraries/visor_protocol/Sources"
out="$(mktemp -d)"
cd "$out"
"$compiler" --compatible --ftls-runtime -module-name VisorProtocol \
    -parse-as-library -c -o Protocol.o \
    -emit-module-interface-path VisorProtocol.swiftinterface \
    --ftls-manifest coverage.json \
    "$sources/AgentPlace.swift" "$sources/SessionPlacement.swift"
swiftc -frontend -compile-module-from-interface VisorProtocol.swiftinterface \
    -module-name VisorProtocol -o VisorProtocol.swiftmodule
cat > main.swift <<'SWIFT'
import Foundation
import VisorProtocol
let encoded = try JSONEncoder().encode([AgentPlace.native, .container, .macosVM])
let places = try JSONDecoder().decode([AgentPlace].self, from: encoded)
precondition(Set(places).count == 3 && places.last?.rawValue == "macos-vm")
precondition(SessionPlacement(rawValue: "runner") == .runner)
print(String(decoding: encoded, as: UTF8.self))
SWIFT
swiftc -use-ld=bfd -Xlinker -z -Xlinker separate-code -I . main.swift Protocol.o "$runtime/Strings.swift" "$runtime/Arrays.swift" -o client
./client
```

Only FTLS reads the two implementation files in this sequence. The
official compiler reads the emitted interface to build the importable
module. Link the object and FTLSRuntime when running a client.

### Testing a keyed record

From the FTLS checkout, with the same pinned Visor source directory as
above, build the original ImageSize definition and a separate official
Swift consumer. This checks the record in isolation.

```sh
swift build --product swiftc
compiler="$PWD/.build/debug/swiftc"
runtime="$PWD/Sources/FTLSRuntime"
sources="$VISOR/libraries/visor_protocol/Sources"
out="$(mktemp -d)"
cd "$out"
"$compiler" --compatible --ftls-runtime -module-name VisorProtocol \
    -parse-as-library -c -o Protocol.o \
    -emit-module-interface-path VisorProtocol.swiftinterface \
    --ftls-manifest coverage.json "$sources/ImageSize.swift"
swiftc -frontend -compile-module-from-interface VisorProtocol.swiftinterface \
    -module-name VisorProtocol -o VisorProtocol.swiftmodule
cat > main.swift <<'SWIFT'
import Foundation
import VisorProtocol
var size = ImageSize(width: 1920, height: 1080)
size.width /= 2
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
let data = try encoder.encode(size)
let decoded = try JSONDecoder().decode(ImageSize.self, from: data)
precondition(decoded == size && decoded.width == 960)
print(String(decoding: data, as: UTF8.self))
SWIFT
swiftc -use-ld=bfd -Xlinker -z -Xlinker separate-code -I . main.swift Protocol.o "$runtime"/*.swift -o client
./client
```

The Linux ARM64 record path exports frozen structs with a single public
initializer. Records of public `Int` and `Int?` fields use up to four
64-bit words. An optional takes two words,
including its tag. Trailing padding belongs to the stride. For example,
a record with an `Int` and a trailing `Int?` has size 17 and stride 24.
FTLS compiles the initializer body and emits metadata, accessors and
the requested protocol witnesses. The runtime uses keyed containers.

The tests under `Tests/Toolchain` cover missing and null optionals,
literal defaults, a private String-backed `CodingKeys` enum that changes
key order and names and omits a property, error paths, hash collections
and copying through `Any`.

### Testing numeric records

Version 8 adds numeric records of one to four fields. Use `Int` and
`Int64` with an optional final `Double?`. A numeric initializer can
default each integer to zero and the optional to nil. The parameters
and coding keys must be in field order. These restrictions apply to
the new numeric layout.

To test the ABI use `SessionUsage.swift` in place of `ImageSize.swift`
in the command above. The same client setup can use
`SessionUsage(input: Int64.max, cost: 0.25)` and `SessionUsage()`.
The first encodes a numeric cost. The second omits that key.
The runtime hashes and compares optional floating-point values using
Swift's semantics, including for signed zero and NaN.

### Testing records with owned Strings

Use the same pinned checkout to compile five source files with FTLS. Run
from the FTLS root in a new shell with `VISOR` set. The client prints
the number of decoded sessions and the size of a migration file in bytes.

```sh
swift build --product swiftc
compiler="$PWD/.build/debug/swiftc"
runtime="$PWD/Sources/FTLSRuntime"
sources="$VISOR/libraries/visor_protocol/Sources"
out="$(mktemp -d)"
cd "$out"
"$compiler" --compatible --ftls-runtime -module-name VisorProtocol \
    -parse-as-library -c -o Protocol.o \
    -emit-module-interface-path VisorProtocol.swiftinterface \
    --ftls-manifest coverage.json "$sources/DirectorySession.swift" \
    "$sources/MigrationFile.swift" "$sources/RelayEndpoint.swift" \
    "$sources/SessionBackupItem.swift" "$sources/SlashCommand.swift"
swiftc -frontend -compile-module-from-interface VisorProtocol.swiftinterface \
    -module-name VisorProtocol -o VisorProtocol.swiftmodule
cat > main.swift <<'SWIFT'
import Foundation
import VisorProtocol
let text = String(repeating: "session", count: 12)
let item = DirectorySession(id: "one", name: text)
var copy = item
copy.name.append("!")
copy.busy.toggle()
let data = try JSONEncoder().encode([item, copy])
let decoded = try JSONDecoder().decode([DirectorySession].self, from: data)
precondition(decoded == [item, copy] && Set(decoded).count == 2)
precondition(item.name == text && copy.busy && !item.busy)
print(decoded.count, MemoryLayout<MigrationFile>.size)
SWIFT
swiftc -use-ld=bfd -Xlinker -z -Xlinker separate-code -I . main.swift Protocol.o "$runtime"/*.swift -o client
./client
```

These structs return indirectly. FTLS uses the Swift caller's storage
for the result, including a one-byte store for a final `Bool`. A
`MigrationFile` occupies 41 bytes with a stride of 48. The value
witnesses retain the Strings on copy and transfer ownership on a move.
When decoding throws, the runtime destroys only the Strings it already
initialized, in reverse coding order.

FTLS metadata version 5 describes records containing a String, with up
to four public properties and eight words. Other fields can be `Int` or
`Bool`. The public initializer returns up to four words in registers.
For values up to 24 bytes the inline value buffer also needs to retain
Strings when copied. Empty String and Boolean literals are supported as
initializer parameter defaults.

### A nested enum in a record

Version 7 adds one nested, public String enum with synthesized Codable.
The record must have a String field and store the enum once. The enum
can have 2 through 256 cases and explicit raw spellings. Adjacent byte
fields, optional managed fields, custom protocol implementations, and
combining this form with CodingKeys remain unsupported.

For example, pass the unmodified `TaskItem.swift` and
`RelayReceipt.swift` to the same compiler command instead of the five
paths above. Use this Swift client to check the direct and indirect
return conventions and the nested type names.

```swift
import Foundation
import VisorProtocol

let task = TaskItem(title: "Check result", state: .active)
let receipt = RelayReceipt(message: "id", outcome: .read)
let encoder = JSONEncoder()
let decoder = JSONDecoder()
let copy = try decoder.decode(TaskItem.self, from: encoder.encode(task))
let reply = try decoder.decode(RelayReceipt.self, from: encoder.encode(receipt))
precondition(copy == task && reply == receipt)
print(copy.state.rawValue, reply.outcome.rawValue)
```

The record codec maps a tag to its raw String in the keyed container.
A custom encoder or decoder that inspects the generic field type can
distinguish this from Swift's synthesized call with the enum type.

## Calling String enum members from Swift

On Linux ARM64, the native module path accepts the original
`ConnectionPath.swift`, `AdminStay.swift` and `ContainerState.swift`
files alongside the models above. Supply the files directly to the same
`--compatible --ftls-runtime` command. The importing Swift client can
call `ConnectionPath.ssh.matches("user@host")`, read
`ContainerState.noEgress.label` and test `AdminStay.untilMovedOut.hours`
for nil. No host enum declaration or tag conversion is needed in the
client.

FTLS metadata version 6 includes public computed getters and nonmutating
instance methods on those enums. Parameters can be `Int`, `Bool` and
`String` up to seven argument registers in total, with two registers
per String. The result can be any of those types or `Int?`. Each member
needs a distinct name. Default arguments, custom protocol witnesses and
mutating members remain unsupported at this boundary.

## Reproducing the headless overlays

Work on a disposable Linux ARM64 lease. Start with clean checkouts at
the revisions in Progress.md. Keep the FTLS checkout outside the app
roots. Record the unmodified headless build and test results first. From
the FTLS root run one of the following, omitting `--apply` to preview:

```sh
swift run --package-path Reference ApplicationOverlay storybook --checkout ../isomer --ftls . --apply
swift run --package-path Reference ApplicationOverlay visor --checkout ../visor --ftls . --apply
```

The overlay checks the Git revision and clean status first. It uses
SwiftSyntax source ranges to lift functions from their enclosing scopes
into small modules in `ftls_extracted`. Function bodies are copied byte for byte. Most signatures are unchanged.
Read-only methods using grid state gain explicit arguments for the
stored fields, recorded under `captures` in the source map. Original sites
forward those fields from self. `Sources.json` maps the extracted functions to their
original files and line numbers. No source from either app is vendored.

From isomer/examples use:

```sh
bazel build --@isomer//headless //isomer/headless/storybook_headless_application
bazel test --@isomer//headless --nocache_test_results --test_output=errors //isomer/headless/... //ftls_extracted:ExtractionTests
```

From visor use:

```sh
bazel build --config=headless //applications/visor_headless
bazel test --config=headless --nocache_test_results --test_output=errors //tests/feature_map_tests/... //ftls_extracted:ExtractionTests
```

Run each pair in the stock configuration, then again with
`--@ftls//Toolchain:enabled --strategy=FTLSCompile=worker` before the
target labels. The extracted sources are the same in both configurations.
Use the same job limit in both and disable remote uploads. In addition to
the app tests, ExtractionTests calls each lifted function through its
module interface. This verifies inputs the UI tests might never exercise.
It does not establish that the app took those paths during the UI tests.

## Timing and checking a linked application

Use release builds of FTLS and Benchmarks. In isomer/examples, with the
FTLS checkout at ../../ftls, a mixed build can be checked as follows:

```sh
tools=../../ftls/.build/release
"$tools/Benchmarks" module --module HighlightPredicates --driver "$tools/swiftc" ftls_extracted/HighlightPredicates_*.swift
ISO_STORYBOOK_STORY=state.observableobject "$tools/Benchmarks" headless \
  bazel-bin/isomer/headless/storybook_headless_application/storybook_headless_application \
  --manifest bazel-bin/ftls_extracted/HighlightPredicates_native/HighlightPredicates.json \
  --expect 'Taps: 0' --screen /tmp/mixed.json
```

For the stock runs omit the manifest and save `--screen /tmp/stock.json`.
For deterministic fixtures add `--compare-screen /tmp/stock.json` to the
mixed run. This checks every complete JSON response, including element order,
ignoring whitespace and object key order. Symbol presence alone cannot
distinguish two ABI-compatible compilers. Pair the manifest check with the
app's own action graph and execution log for the same build configuration.
For Visor set `fixture=snapshot` and `fixture.screen=chat` with env,
use `bazel-bin/applications/visor_headless/visor_headless`, and pass the DigitParsing,
SymbolLayout, TextHelpers, ClientHelpers and InterfaceHelpers manifests.
With `--paths` also include PathBodies and AppearanceBodies. Use unstripped binaries. The
headless check requires a nonempty successful screen for every request,
checks that every manifest symbol is defined in the linked executable,
and measures startup through the first complete ls response and subsequent
ls commands separately. JSON decoding and assertions run outside each
sample. Linux peak resident size is from GNU time if available, with its
launch overhead included in both startup samples.

For fixtures that can change on startup, add `--replies /tmp/stock` and
`--replies /tmp/mixed` respectively. Use fresh directories per fixture
and the same run counts. Compare saved captures even when the two
executables run on separate leases.

```sh
Benchmarks compare-replies /tmp/stock /tmp/mixed --runs 5 --requests 4
```

The comparison checks every launch and request in order and reports the
first replies separately from later ones. A mismatch in either group
fails the command. Both variation columns count replies differing from
stock launch 1, request 2, including differences shared by both binaries.
Missing replies, extra JSON files and invalid screens also fail.

The module benchmark times in-memory compilation and comment-only edits,
checking object identity and the parse count. It alternates FTLS and Swift
CLI object builds on the same inputs and flags, after one warmup each.
Keep the first launch, subsequent samples and Bazel builds separate.
Use Bazel profiles to distinguish wall time from concurrent action work.

The driver also accepts an explicit `--ftls-import Vendor.swiftinterface`.
The reader checks the header and platform and consumes scalar free
functions with no default arguments, effects or implementation bodies.
An unsupported declaration rejects the interface. FTLS uses standard
Swift symbols when the signature consists of Int, UInt, Bool, Float,
Double and Void results with supported ASCII identifiers and labels.
Other supported signatures, including Unicode.Scalar and small optional
unsigned results, use an explicit symbol in the declaration. A name
that would require whole-identifier substitution also uses that path.
The grammar is documented in [Swift's ABI manual](https://github.com/swiftlang/swift/blob/main/docs/ABI/Mangling.rst).

## Checking original coverage

Pass `--source-map ftls_extracted/Sources.json` to `Benchmarks headless`
with every selected `--manifest`. Add `--symbols-only` for a link audit
without running the app. Use maps and manifests from the same checkout
and configuration. The tool checks every manifest symbol using nm, then
requires exactly one matching module, file and declaration name for
each extraction. Overloads with ambiguous names fail this check. Each
symbol can support one original declaration. Per-module totals merge
overlapping original line ranges within each source. Unmapped definitions,
such as generated call adapters, appear separately.

These are declaration ranges including comments and braces. The map
identifies original locations in a pinned checkout. It does not verify
the contents of an arbitrary map or measure execution coverage.

## Stateless view bodies

Add `--views` to ApplicationOverlay's Storybook command on a fresh
checkout. The additional selection includes TextStylesStory,
TextWeightsStory, TextTrackingStory, TextMarkdownStory, TextCustomFontStory,
TextFitStory, LabelStory, TextDecorationStory and TextLinesStory from
stories/Text.swift. Layout.swift contributes FramesStory, LayoutPriorityStory,
StacksStory and GridStory. Shapes.swift contributes BasicShapesStory.
The original files generate the listings and supply all fourteen
implementations in stock mode. In mixed mode the
library sees copies with just those structs replaced by host witnesses.
The extracted structs go to the native FTLS view parser.
Use `ISO_STORYBOOK_STORY` values `text.styles`, `text.weights`,
`text.tracking`, `text.markdown`, `text.custom`, `text.fit`, `text.label`, `text.decoration`,
`text.lines`, `layout.frames`, `layout.priority`, `layout.stacks`, `layout.grid`
and `shapes.basic` to compare the screens. Check
`StoryBodies_native/StoryBodies.json` alongside the predicate manifest.

This is an opt-in lowering of a restricted family of ViewBuilder bodies.
FTLS parses the original declarations, verifies the stack, text and
modifier arguments, embeds UTF-8 chunks as native constants and calls
Swift functions for each operation. The host supplies SwiftUI objects,
actor isolation, reference counting, View witnesses and type metadata.
Its stateless stacks, grids and rows use ForEach over type-erased children.
Grid accepts direct GridRow children only. ZStack supports the nine standard
alignments. Rectangle, RoundedRectangle with a literal corner radius,
Circle, Capsule and Ellipse can use a named Color fill with optional
literal opacity. Uniform padding takes a numeric literal. Identity and
layout may differ from a ViewBuilder tuple. Keep state on the enclosing
host, outside the type-erased children. A private let initialized to a
plain string literal can supply Text. Its value is embedded in the getter as verbatim text. Edits invalidate
the enclosing getter. Localized keys support interpolation of static
Text views and system images. The adapter appends each interpolation
to Isomer's LocalizedStringKey builder, preserving inline styles. The host
adapter lives in Toolchain/Isomer. Only a consuming Isomer graph builds it.

### Storybook Bool bindings

Add `--controls` alongside `--views` to select `ToggleStory` from
Controls.swift as well. The stock host keeps the original private
`@State` declarations and passes their projected bindings in declaration
order on each render. FTLS resolves the binding slots, emits calls to
construct toggles with literal titles or single-view labels, and supports
`.disabled` with a Boolean literal. A conditional String interpolation
such as `\(wifi ? "on" : "off")` reads the current Bool and branches in
the native object. The initializer is used only by the host. Control
actions retain their bindings independently of the temporary builder.
Only private Bool state with literal initializers is accepted. Arbitrary
property wrappers, dynamic child identity and general closures are outside
this subset.

**Literal toggle titles are verbatim.** The adapter passes a `String`
to `Toggle(_:isOn:)`. This matches [the pinned Isomer initializer](https://github.com/AttilaTheFun/isomer/blob/66fcdc2fdf8b26561874a2d35164efa8038107ed/shared/swift_ui_core/Controls.swift#L544-L549),
which converts even a literal to `String` before constructing
[`Text`](https://github.com/AttilaTheFun/isomer/blob/66fcdc2fdf8b26561874a2d35164efa8038107ed/shared/swift_ui_core/Text.swift#L56-L65).
[Apple SwiftUI](https://developer.apple.com/documentation/swiftui/localizedstringkey)
uses a localization key for a literal title. The adapter's title path
does no translation lookup and displays Markdown punctuation literally.
The explicit label form `Toggle(isOn: $wifi) { Text("**Wi-Fi**") }`
uses the adapter's separate localized text path.

To check this body independently on Linux ARM64, use a disposable Isomer
checkout at `66fcdc2fdf8b26561874a2d35164efa8038107ed`. Run from FTLS.

```sh
set -e
swift build
swift run --package-path Reference ApplicationOverlay storybook --checkout ../isomer --ftls . --apply --views --controls
out=$(mktemp -d)
for opt in -Onone -O; do
  .build/debug/swiftc "$opt" -module-name StoryBodies -c --ftls-view-bodies \
    ../isomer/examples/ftls_extracted/ControlsBodies.swift -o "$out/Controls.o" \
    --ftls-declarations "$out/Decl.swift"
  swiftc -use-ld=bfd -Xlinker -z -Xlinker separate-code -swift-version 6 Tools/ToggleProbe/main.swift "$out/Decl.swift" "$out/Controls.o" -o "$out/probe"
  "$out/probe"
done
```

The recording host checks the native calls, including slot order, title
and icon bytes, disabled state, and conditional text across eight input
states. It simulates actions by updating the indicated slots and calling
the body again. It cannot verify SwiftUI state persistence, hit testing
or Isomer rendering. For those, compare the `controls.toggle` story in
the stock and mixed headless applications. Keep this workload separate
from measurements of the earlier `--views` selection.

The plain titles in `ToggleStory` cannot detect this localization limit.
For a separate diagnostic on a disposable checkout, change the Wi-Fi
title to `"**Wi-Fi**"` in both the original Controls.swift and the
extracted ControlsBodies.swift after applying the overlay. Compare the
visible title in stock and mixed Isomer at the same pin. Both should
retain the asterisks. Check the explicit `Text` label form separately
for emphasis. Keep these modified fixtures out of application coverage
and timing results.

Native module actions accept `-D NAME` or `-DNAME`. A library's
`defines` list applies to its implementation in either build mode.
The conditional parser supports line-oriented #if, #elseif, #else and
#endif, with flags, booleans, arch, os, canImport, parentheses, !, &&
and ||. The worker cache key includes definitions and interface contents.
canImport sees Swift, the Foundation subset and the supplied modules.
Unsupported conditions, including version tests, fail explicitly.
Inactive branches must still tokenize. The parser preserves byte and
line offsets by masking inactive text.

To inventory the actual action, run the build first so its generated
sources exist. In isomer/examples, for example:

```sh
bazel aquery --@isomer//headless 'mnemonic("SwiftCompile", //isomer/storybook)' \
  --output=jsonproto --include_param_files > /tmp/Storybook.actions
../../ftls/Reference/.build/debug/Compatibility --module Storybook \
  --actions /tmp/Storybook.actions --execution-root "$(bazel info execution_root)" --json
```

The scanner requires exactly one matching compile action and a distinct,
expanded list of Swift paths. Use `--mnemonic FTLSCompile` on mixed builds.
Use the normal target's action for source denominators, before applying
the overlay. Count generated inputs separately when interpreting results.

## Integer operations and arrays

Both backends support bitwise operations, checked integer conversions
and smart shifts. Negative counts reverse the direction. Magnitudes at
or above the operand width yield zero or the sign extension of the input.
Closed ranges and unit strides stop before stepping past an endpoint.
Only literal strides of 1 and -1 are supported.

The ARM64 runtime path accepts `[Int]`, `[UInt8]`, `[Bool]` and `[String]`.
Inputs are borrowed. Results transfer one strong reference to the caller.
Swift implements bounds checks, copy-on-write and allocation. Mutations
pass a consuming reference and receive its replacement. The compiler
releases owners on scope exit, including early return, break and continue.
In optimized builds an integer array subscript with built-in `^=`
uses a single consuming helper. Link the matching FTLSRuntime for
`ftls1_bytes_xor` and `ftls1_ints_xor`. The helper performs Swift's
checked subscript update after evaluation of the index and right operand.
Array iteration takes a snapshot, so the body can mutate its source.
Mutable managed reads preserve a snapshot across subsequent mutations.
The same cleanup applies to supported struct fields and optionals.
String elements use two registers. Removing the first element returns the
updated array and both words of the String. An iteration owns the element
until its last use, including when the body exits early. Generic element
types outside these four specializations remain unsupported.

The following expression builds an intermediate String array and joins it
through FTLSRuntime. The underlying integer formatting is shared with
interpolation. Calling `joined()` uses an empty separator.

```swift
public func formatReadings(_ values: [Int]) -> String {
    values.map { String($0) }.joined(separator: ", ")
}
```

To time the expanded QR module from the Visor checkout use

```sh
tools=../ftls/.build/release
"$tools/Benchmarks" module --runtime --module SymbolLayout --runs 9 \
  --driver "$tools/swiftc" ftls_extracted/SymbolLayout_*.swift
```

The extraction test includes a second, stock-compiled copy of the QR
helpers scoped to the test binary. It compares every byte pair,
multiple message lengths at each error-correction degree from 1 to 30,
finder patterns and all 40 QR grid versions. The application itself
links only the selected implementation of each extracted helper.

## String runtime

For native modules, use `runtime = True` in ftls_swift_library, or pass
`--ftls-runtime` and link FTLSRuntime. The library API is
`NativeModule("Example", runtime: true)`. Swift host functions implement
Unicode-aware comparisons, prefix, suffix, substring, count and isEmpty.
Incoming String arguments are borrowed. Results transfer ownership.
FTLS tracks scoped bindings and expression temporaries, including optional
payloads and struct fields. A borrowed field must outlive its parent only
when the compiler makes an owned copy. General class ARC remains open.
Optional String and supported optional arrays use a zero object word for
nil at Swift call boundaries. Internally FTLS keeps a separate tag.

Literals up to 15 UTF-8 bytes use the 64-bit little-endian
inline layout described by Swift's [SmallString](https://github.com/swiftlang/swift/blob/main/stdlib/public/core/SmallString.swift)
and [StringObject](https://github.com/swiftlang/swift/blob/main/stdlib/public/core/StringObject.swift).
Longer literal segments up to 4096 UTF-8 bytes are assembled through
Swift. Interpolation supports String, Bool and integer values. The runtime
also handles UTF-8 conversion and selected split, case and slicing operations.
This ABI targets ARM64. The current application checks run on Linux.

The Visor overlay also extracts two message formatters, the version label,
four shared-folder methods and both Base64URL methods into TextHelpers.
Marker strings and the encoding alphabet are explicit parameters. A generated FolderProjection holds the two path
fields and the four original method bodies. Public free functions construct
that projection from the host fields, or call its static methods. The
projection and forwarding glue are excluded from original coverage.
ClientHelpers receives retryDelay, key and said from VisorClient.
InterfaceHelpers receives join, megabytes, size and line from VisorUI.
The host retains the enclosing types, isolation and visibility. The
extracted bodies compile as free functions on both sides.

Fast and Compatible can bind independent values from an unlabeled
tuple literal or a conditional with two matching tuple literals.
The first literal supplies element types. Only the selected arm executes,
with a separate owned result for each managed element. Discards release
their results. This does not expand the ABI for tuple parameters or returns.
Explicit still rejects tuple destructuring. The line helper uses a fused
String conversion of the first split component, with a single scalar
separator, optional omittingEmptySubsequences and a literal fallback.
The runtime asks Swift for at most one split.

Optional map and flatMap accept a nonescaping closure with a single
expression and one shorthand or named argument. Both trailing and
parenthesized closure syntax work. The compiler
inlines it in the present branch. Nested optional result types are
unsupported. Immediate calls to optional map and flatMap can take
inferred-root key paths such as `frame.map(\.size.height)`. The parser
turns each path into the equivalent shorthand property reads. The
path never becomes a stored KeyPath value. Explicit roots, subscript
components, chaining within a key path and method paths remain unsupported.

Read-only optional chains evaluate the receiver once. A nil receiver
skips the remaining calls, arguments and indices. For example,
`words?[i].uppercased()` returns nil without reading the index when
`words` is nil. Chaining an optional result keeps one optional layer.
Parentheses end a chain. The native and Wasm value paths both support
optional chains over their respective types. Assignments and mutating
calls through optional chains are unsupported.

Array map, compactMap, filter, contains and allSatisfy accept the same
single-expression closures and operate on a snapshot. In a condition,
write `if items.contains(where: { $0 > limit }) { … }` so the closing
parenthesis separates the predicate from the body. A map
allocates the output at its final count. Filter and compactMap append
selected elements in input order. A compactMap closure must produce
an optional of a supported array element type. A property returning an
optional also works as an immediate key path. For example,
`words?.compactMap(\.nonemptyName) ?? []` can select a computed
`String?` property defined on String. Provide a result array type
when the closure needs context for a nil literal. Contains and
allSatisfy stop on the first decisive element. Supported array elements
are UInt8, Int, Bool and String. The identity path works with map and with
Boolean predicates like `flags.contains(where: \.self)`. Arrays of
arbitrary records and general first-class closures remain unsupported.

A for loop can iterate a string's UTF-8 bytes via an owned byte snapshot.
Byte switch statements support ASCII or integer constants, ranges and
comma-separated alternatives, with a required default. A case contains
one expression, a value return or a continue targeting the enclosing loop.
The general Swift pattern language remains open.

From the FTLS checkout, after generating the Visor overlay, run

```sh
.build/release/Benchmarks visor --sources ../visor/ftls_extracted \
  --driver .build/release/swiftc --runs 9
```

Add `--worker` to replay one comment edit per module per round. This
mode makes scratch copies and runs the three modules in order, comparing
fresh and incremental requests inside one JSON worker. It alternates the
order of the two passes, verifies byte-identical objects, and reports
the sum of three request latencies, parsed files and reused functions.
The timing includes IPC, file reads and object writes. It excludes
process startup, Bazel, module materialization and application linking.

Without `--worker` the tool compares public symbols and links one optimized Swift caller twice
against the three free-function modules. Both runs use the same stock
binary module declarations. Only the FTLS link includes FTLSRuntime.
The tool checks workload checksums, discards the warmup pair and alternates
the process order. Timers exclude startup, compilation and linking.
The text checksum measures output lengths. For exact string comparisons
run the overlay tests.

Add `--paths` to the Visor overlay for six enums. PathBodies receives unchanged ConnectionPath.swift
and ContainerState.swift, plus the declaration of SuperCompactStatus.Phase.
For AgentKind and PushKind the overlay copies the case declarations and
selected getters into PathBodies. The host retains custom decoding,
initializers, static members and case lists. In particular AgentKind's
unavailable case still gets its own tag even though allCases omits it.
AppearanceBodies receives VisorAppearance.swift. The flags are
`--ftls-enum-bodies --ftls-runtime`. The generated stock wrappers retain
their original types and synthesize conformances. Each maps self to an
Int32 with an exhaustive switch in declaration order. This avoids relying
on the compiler's storage width or on CaseIterable's allCases. The
additional tests exercise all cases via VisorProtocol and VisorClient.
Check both manifests alongside all five free-function module manifests.

In the native String runtime subset, enums accept implicit or unescaped
explicit String raw values. FTLS diagnoses duplicates. Reading rawValue
supports up to 64 cases. A String enum with synthesized `CaseIterable`
can map `allCases` directly to the raw values, in declaration order, via
`map(\.rawValue)` or a matching one-expression closure. Custom `allCases`
and `rawValue` implementations are rejected. The rawValue initializer
and general synthesis of RawRepresentable remain unsupported.

### Associated values

The private value representation supports one unlabeled associated
value per case. It uses a declaration-order tag and shares slots between
cases with identical payload types. Copies, destruction and synthesized
Equatable inspect only the active payload. Both parsers accept
`case .text(let value)` and `case let .text(value)` in if, guard and
switch. A case without a binding checks only its tag. A bound value is
a snapshot even if its original variable is subsequently reassigned.

```swift
enum Field: Equatable {
    case null, text(String), words([String])

    var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }
}
```

This example requires the ARM64 Swift runtime. Scalar payloads also
work on Wasm. The private representation cannot cross an ordinary
Swift module boundary. In `--ftls-enum-bodies` mode the host may
call instance bodies by passing an Int32 case number and **one separate
argument** if the enum has payloads. Every associated value must have
the same supported nonoptional type. Supply a valid placeholder of that
type for an empty case. The host keeps the Swift enum and its metadata.
A payload enum has at most 64 cases and 128 scalar slots. Recursive
types, multiple associated values, labeled payloads and bindings shared
by multiple switch patterns remain unsupported.

### Standalone connection state comparison

The pinned VisorClient file declares `State` inside the observable
connection class. Extract the enum verbatim, then compile it as a
top-level type. This tests the original two getters in isolation.
It excludes the enclosing class, actor isolation and observation.
From the FTLS root on Linux ARM64 set `VISOR` to Visor at
`158df38166e31433bd1bf235f0cb855191659a2c` and run

```sh
set -eu
swift build --product swiftc
dir=$(mktemp -d)
src="$VISOR/libraries/visor_client/Sources/AgentServerConnection.swift"
sed -n '/^    public enum State: Equatable {$/,/^    }$/p' "$src" > "$dir/State.swift"
test -s "$dir/State.swift"
cat > "$dir/main.swift" <<'SWIFT'
for input in ["", "β", String(repeating: "λ📱", count: 1024)] {
    let states: [State] = [.disconnected, .connecting, .connected,
                           .offline(input), .failed(input), .needsAuthentication]
    for (tag, state) in states.enumerated() {
        precondition(ftls_State_label(Int32(tag), input) == state.label)
        precondition(ftls_State_wantsAuthentication(Int32(tag), input) == state.wantsAuthentication)
    }
}
SWIFT
for mode in explicit fast compatible; do
    set --
    if [ "$mode" != explicit ]; then set -- "--$mode"; fi
    for opt in -Onone -O; do
        .build/debug/swiftc -module-name StateProbe --ftls-enum-bodies \
            --ftls-runtime "$@" "$opt" -c "$dir/State.swift" -o "$dir/State.o" \
            --ftls-declarations "$dir/Imports.swift" --ftls-manifest "$dir/manifest.json"
        swiftc "$opt" "$dir/State.swift" "$dir/Imports.swift" "$dir/main.swift" \
            Sources/FTLSRuntime/Strings.swift Sources/FTLSRuntime/Arrays.swift \
            "$dir/State.o" -o "$dir/check"
        "$dir/check"
    done
done
```

### Standalone PushKind comparison

In enum body mode a public static String literal or computed type
property exports a getter without the instance tag. To compare the
unchanged PushKind file with Swift independently of the overlay, use a
clean checkout of the pinned Visor revision. From the FTLS root on
Linux ARM64, with `VISOR` set to that checkout, run

```sh
set -eu
swift build --product swiftc
src="$VISOR/libraries/visor_protocol/Sources/PushKind.swift"
dir=$(mktemp -d)
cat > "$dir/main.swift" <<'SWIFT'
precondition(ftls_PushKind_waiting() == PushKind.waiting)
precondition(ftls_PushKind_everyKind() == PushKind.everyKind)
for (tag, kind) in PushKind.allCases.enumerated() {
    precondition(ftls_PushKind_title(Int32(tag)) == kind.title)
}
SWIFT
for mode in explicit fast compatible; do
    set --
    if [ "$mode" != explicit ]; then set -- "--$mode"; fi
    .build/debug/swiftc -module-name KindProbe --ftls-enum-bodies \
        --ftls-runtime "$@" -O -c "$src" -o "$dir/Kind.o" \
        --ftls-declarations "$dir/Imports.swift"
    swiftc -use-ld=bfd -Xlinker -z -Xlinker separate-code -O "$src" "$dir/Imports.swift" "$dir/main.swift" \
        Sources/FTLSRuntime/Strings.swift Sources/FTLSRuntime/Arrays.swift \
        "$dir/Kind.o" -o "$dir/check"
    "$dir/check"
done
```

This compares two implementations in a standalone executable. The
existing headless overlay selects only the title getter from PushKind.

## Reading Bazel traces

Add `--profile=/tmp/build.json` to a single Bazel invocation. Run
`Benchmarks profile /tmp/build.json --elapsed 12.345 --matching ftls_extracted`
with the actual Bazel elapsed seconds from the same invocation. Repeat
`--matching` for other target fragments. The profile reader accepts
Bazel's uncompressed JSON trace. It measures complete action processing
events, including any scheduling, sandbox and cache work in each event.
For overlapping actions the sum of their durations is aggregate work.
The union counts each instant once. The compile union includes SwiftCompile
and FTLSCompile events. Interface materialization and links have their own
mnemonics. A no-op build can have zero compile events.

Time outside recorded actions includes analysis and other Bazel work as
well as gaps and events omitted by profiling. Avoid attributing it all to
Bazel overhead. Use the execution log to check which actions ran locally
and which hit a cache. Measure compiler-only latency and peak RSS with
`Benchmarks module` separately. The Bazel client's peak RSS cannot
measure its persistent servers, compilers or workers.

## Paired application measurements

Use a fresh disposable Linux ARM64 checkout with the pinned overlay
applied, including `--views` for Storybook or `--paths` for Visor.
Build the release Benchmarks product first. The runner uses Bazel, GNU
timeout, jq, nm and /usr/bin/time for peak RSS when available. Run one
of the following commands in the FTLS checkout per fresh lease.

```sh
.build/release/Benchmarks applications storybook --workspace /root/isomer/examples \
  --rounds 3 --seconds 525 --output /tmp/story --mixed-first
.build/release/Benchmarks applications visor --workspace /root/visor \
  --rounds 3 --seconds 525 --output /tmp/visor --mixed-first
```

On a second fresh lease omit `--mixed-first`. The runner starts the
Bazel server with `bazel info server_pid`, capturing its output in
server.log before the build samples. Only the very first
prepare action on a fresh build tree is a clean sample. The later
prepare actions include configuration switches or reuse of a warmed
configuration. Report them separately. A round runs both compilers,
reversing their order in the next round. Each side runs the following
steps in order.

1. Prepare the unedited application. For the mixed configuration verify
   linked symbols against all the overlay manifests and Sources.json.
2. Capture three launches with two additional ls queries each. Compare
   all paired replies for text.styles or the Visor chat snapshot.
3. Measure an unchanged build. Edit the upper bound of the decimal digit
   predicate from 9 to 8 in the generated source. Require a single
   matching range in isDigit or hexValue and save the file, declaration
   and edited source in each .edit.source file. The round comment
   makes the content distinct across rounds and identical within a pair.
4. Measure the changed build. Require exactly one uncached action for the
   edited library using the expected compiler and execution strategy.
   Restore the generated file and rebuild. Treat restoration separately
   since Bazel can reuse the prepared artifacts.

The output directory must be new and outside the checkout. It contains
the original generated source, invocation arguments, logs, exit codes,
profiles, execution logs for edits, JSON replies and linked coverage.
The runner refreshes builds.txt after each successful profile, status
before each command and completed after each verified pair. The .load
files record guest CPU counters, memory and load averages with UTC epoch
timestamps. Where available, they include Linux cgroup anonymous and
file cache byte counts. These are snapshots across the guest, including
Bazel and its dependencies. Use the module benchmarks for compiler RSS.
Record Nimbus host usage separately during the run and save
progress outside the lease. Guest load alone cannot identify contention
from other machines.

The per-command limits are 60 seconds for server startup, 405 seconds
for the initial build, 75 seconds for subsequent builds and 45 seconds
for the other steps. The remaining invocation budget can shorten each
limit. A timeout during a pair skips its remaining steps, records the
failed step in timeouts and allows later rounds to run within budget.
The command exits with an error if any pair failed.

Reserve time outside the command budget for setup, copying results and
releasing the lease. A failed edited build restores the source before
returning an error. An external kill may bypass cleanup. Discard the
checkout after each run. Only aggregate complete, verified pairs.

## Compare Storybook geometry

On Linux use a disposable Isomer checkout at
`66fcdc2fdf8b26561874a2d35164efa8038107ed`. Apply the Storybook
overlay with `--views` first. Isomer's ordinary headless driver returns
labels and actions without coordinates. Its separate layout service
reports text frames but normally skips unnamed shapes. In both builds
the same test-only patch observes those nodes after layout and includes
the shape description and resolved fill components. It leaves the
application sources and layout algorithm unchanged.

From the root of that Isomer checkout with FTLS alongside it, use a
fresh directory outside the workspace for the two binaries and results.

```sh
probe="$(cd ../ftls/Tools/StorybookGeometry && pwd)"
out="$(mktemp -d)"
git apply "$probe/ObserveShapes.patch"
cd examples
mkdir ftls_geometry
cp "$probe/BUILD.bazel.in" ftls_geometry/BUILD.bazel
cp "$probe/main.swift" ftls_geometry/
args="--@isomer//headless --symlink_prefix=/ --jobs=6 --strategy=SwiftCompile=local --remote_cache= --remote_upload_local_results=false"
app=isomer/headless/storybook_headless_application
bazel build $args --@ftls//Toolchain:enabled --strategy=FTLSCompile=worker \
  --execution_log_json_file="$out/mixed.actions" "//$app" //ftls_geometry:Geometry
bin="$(bazel info bazel-bin --symlink_prefix=/)"
cp "$bin/$app/storybook_headless_application" "$out/mixed"
bazel build $args --execution_log_json_file="$out/stock.actions" "//$app" //ftls_geometry:Geometry
bin="$(bazel info bazel-bin --symlink_prefix=/)"
cp "$bin/$app/storybook_headless_application" "$out/stock"
cp "$bin/ftls_geometry/Geometry" "$out/"
(cd "$out" && ./Geometry)
```

Check the execution logs for the two mixed worker actions and the
stock Storybook SwiftCompile. The probe starts each binary separately
for each story and window size, waits for Result and writes one JSON
file per launch. It compares every reported item in order, including
frame, label, kind, identifier, depth and layer. It also requires three
aligned grid columns with four rows and five filled shape frames per
shape-bearing story. This checks headless geometry at the two specified
sizes. Text rasterization and final pixels require a graphical renderer.
