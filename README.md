# FTLS · Faster Than Light Swift

FTLS compiles a growing subset of Swift to WebAssembly and ARM64.
The compiler is written in Swift. It builds a complete module in memory,
or a relocatable Mach-O or ELF object, without invoking LLVM, an assembler or a linker.

The name and direct code generation approach pay homage to
**[Faster Than Light Compiler (FTLC)](https://github.com/rysana-os/ftlc)**.
FTLS is a separate project with an independent implementation.

The goal is fast feedback when developers and agents edit large Swift
applications. The compiler covers numeric functions, control flow, fixed-layout structs,
methods, extensions, overloads and SIMD math. The experimental
[ARM64 Bazel integration](Documentation/Applications.md) compiles selected
functions from Visor and stateless view bodies from Isomer's Storybook
alongside stock Swift. An optional native runtime handles String and
selected Array operations. The worker retains recently edited modules
and reports which source declarations emitted each linked symbol.
In the [Linux ARM64 VisorHeadless build](Progress.md#linked-transcriptentry-predicate)
at Visor `a382febf`, FTLS supplied 173 implementations (one synthesized)
and four descriptor-only files out of 348. FTLS compiled all 135
VisorProtocol files, all 20 VisorServices files and VisorPasteboard's
one file into three objects. Stock Swift imported all three interfaces,
compiled source from six other Visor modules and performed the final link.
Each build ran 83 tests, skipped 12 and failed none.
The [earlier headless measurements](Documentation/HeadlessResults.md)
cover a different revision. FTLS still needs the host toolchain for
general Swift modules, application linking and its own bootstrap.

## Try it

The tested development environment uses Swift 6.4.2 on Linux arm64 and
Node 18.19.1. On macOS, both build systems were also tested with Xcode
27.2. To cross-compile just the library from a Mac, use
`swift build --target FTLS --triple arm64-apple-ios17.0 --sdk "$(xcrun --sdk iphoneos --show-sdk-path)"`.
Run from the repository root. Native builds need only Swift Argument Parser for the command-line tools.
SwiftSyntax is isolated in the optional [reference package](Reference).

```sh
swift build
.build/debug/swiftc Examples/*.swift -o /tmp/Examples.wasm --timings
node -e 'const b=require("fs").readFileSync("/tmp/Examples.wasm"); WebAssembly.instantiate(b).then(({instance})=>console.log(instance.exports.fibonacci(20)))'
```

This prints `6765`. The same module exports `primeCount(1000)` → 168,
`factorial(10)` → 3628800 and `mandelbrot(64)` → 61156. See
[Examples](Examples) for their source. Use `-` for stdin or `-o -` for raw
Wasm on stdout. Diagnostics and optional timing JSON go to stderr.
Optimized Float vector code can use NEON or Wasm SIMD. Use `--no-optimize`
to disable IR optimizations and target Wasm engines without SIMD.
Explicit is the default.
Use `--fast` or `Compiler(configuration: .init(typeChecking: .fast))`
to infer local types from their initializers, including in server mode.
Use `--compatible` for bounded overload inference with result context.
`--inference-limit` controls its budget. This profile supports a subset
of the Swift type system.

## Try the ThreeCore workload

The [test fixture](Tests/ThreeCore) includes Three's original Matrix4.swift
and a subset of Rotation.swift. Compile the three files together in Fast mode.

```sh
.build/debug/swiftc --fast Tests/ThreeCore/*.swift -o /tmp/Three.wasm
node -e 'const bytes=require("fs").readFileSync("/tmp/Three.wasm"); WebAssembly.instantiate(bytes).then(({instance})=>console.log(instance.exports.cross(1,0,0,0,1,0)))'
.build/debug/swiftc --fast --target arm64-macos Tests/ThreeCore/*.swift -o /tmp/Three.o
```

The Wasm call computes the cross product of the first two unit vectors
and returns `[0, 0, 1]`. Use scalar wrappers such as `threeProbe` to call
native code from a C host. The [aggregate convention](Documentation/Architecture.md)
is internal to FTLS. The full ThreeCore module needs more Swift features.

The complete [Rotation.swift](Tests/Rotation) also compiles unchanged.
It uses five Float math functions. Link native objects with `-lm` or
provide those functions when instantiating the Wasm module.

```sh
.build/debug/swiftc --fast Tests/ThreeCore/Matrix4.swift Tests/Rotation/*.swift -o /tmp/Rotation.wasm
node -e 'const env={sinf:Math.sin,cosf:Math.cos,asinf:Math.asin,acosf:Math.acos,atan2f:Math.atan2};WebAssembly.instantiate(require("fs").readFileSync("/tmp/Rotation.wasm"),{env}).then(({instance})=>console.log(instance.exports.rotationProbe(3,0.375,4)))'
```

Add `Tests/Geometry/*.swift` to the Rotation command to exercise
[ray and vertex math](Tests/Geometry). Ray and Vertex are unmodified
declarations. The ray-box test uses a small replacement for its enclosing
class and geometry storage. A triangle probe adapts the intersection
math to two fixed triangles, including a degenerate face skipped by
`guard ... else { continue }`.

## Emit ARM64 objects

```sh
.build/debug/swiftc --target arm64-macos Examples/*.swift -o Examples.o
.build/debug/swiftc --target arm64-linux Examples/*.swift -o Examples.elf.o
```

Both targets can be cross-compiled. Link the result with the matching
system linker. A C caller can declare `int32_t fibonacci(int32_t);`.
Use `try compiler.compile(source, to: .arm64(.macOS))` or `.arm64(.linux)`
to get the same bytes in memory. Int and UInt are 64-bit on ARM64 and
32-bit on wasm32. This is a scalar C interface. Full Swift ABI support and general
module imports remain future work.

For a self-contained Linux ARM64 program, pass `--link-entry entry` and
define `func entry() -> Int32`. The [experimental linker](Documentation/Linking.md)
also works from a compilation session and server requests.

## Embed the library

The [browser Worker check](Tools/BrowserWorker/README.md) runs FTLS
itself in Chromium. It compiles edited Swift to Wasm in memory and
keeps the last working function after a diagnostic.

Add the FTLS package to an application, for example with a local checkout
using `.package(path: "../ftls")` and the target dependency
`.product(name: "FTLS", package: "ftls")`.

```swift
import FTLS

let compiler = Compiler()
let bytes = try compiler.compile("""
    func twice(_ n: Int32) -> Int32 { n * 2 }
    """, to: .wasm)
```

The result is a complete `[UInt8]` module. Instantiate it in a WebAssembly
runtime and call the exported function. The compiler performs synchronous
CPU work. Use a worker task off the UI thread. A compiler can be shared
across tasks. Give each project a single owner for its mutable session.

```swift
var session = compiler.makeSession()
session.update(SourceFile(name: "A.swift", source: "func answer() -> Int32 { f() }"))
session.update(SourceFile(name: "B.swift", source: "func f() -> Int32 { 42 }"))
let first = try session.compile()
session.update(SourceFile(name: "B.swift", source: "func f() -> Int32 { 43 }"))
let edited = try session.compile()
print(edited.metrics.filesParsed, edited.metrics.functionsReused) // 1 1
```

On scalar modules the session also reuses unchanged functions within an
edited file when the ordered symbol table and target stay the same.
`declarationsReused` counts declarations skipped during indexing, including
those in unmodified files on the scalar path. Value
modules compare declarations and imports before reusing bodies and
invalidate callers that could inline edited helpers.

For one-shot builds, `try await compiler.compileConcurrently(sources: files, to: .wasm, parallelism: 4)`
parses files and compiles scalar bodies on up to four tasks. Value modules
parallelize parsing and lower bodies in source order. Use `swiftc -j 4`
for one-shot CLI builds. Server requests are sequential. Set `--jobs 4` on
Benchmarks to time the parallel path and compare its bytes with serial output.

An error throws a `CompilerDiagnostic` with file, zero-based UTF-8 byte
offset, one-based line and UTF-8 column, and message. Cancellation is checked
between files and functions. Source and tree data stay in the session until
updated, removed or discarded.

## Link a Swift package in memory

Use `WasmPackageSession` for a resolved product.
The host supplies the package identity, product name, roots, direct
target dependencies and project-relative Swift sources. FTLS does not read
the filesystem, run a manifest or fetch remote dependencies.

A browser or editor can validate the host's selection before requesting
any file contents. For example, take a single library product whose name
differs from its root target.

```swift
import FTLS

let path = "Sources/Rules/Double.swift"
let selected = try WasmPackageSession.Selection(
    product: .init(package: "demo", name: "ScoreKit", target: "Rules"),
    targets: [.init(name: "Rules", paths: [path])]
)
var session = try selected.makeSession(sources: [
    SourceFile(name: path, source: "public func twice(_ n: Int32) -> Int32 { n * 2 }")
])
let bytes = try session.compile().bytes
```

For a library with multiple roots, use the throwing initializer
`Product(package:name:libraryTargets:)` with one to eight distinct
names. For example, pass `["Models", "Render"]` if both modules
should export public functions. The `roots` property lists them in
declaration order. The original `target` returns the first root.

Supply the combined dependency graph in depth-first build order.
Visit the roots from left to right and follow direct dependencies in
declaration order, including each module only once. A root can depend
on another root. This creates no implicit imports. Each root must
export a public scalar function and exported names must be unique
across roots. A collision gives a diagnostic naming both modules.
For a SwiftUI screen use `.snapshotView`. The identity, product, kind,
ordered roots, module names, direct edges and target membership participate in
selection equality. Per-target paths sort by their original UTF-8 bytes.
With two independent descriptions, compare them before granting files
and pass the second as `matching:` to `makeSession`. A host that only
needs to compare graphs can call `Selection.checkedTargets(_:root:)`
or `Selection.checkedTargets(_:roots:)`.
That check does not imply the compiler supports a given executable.

This API accepts at most eight local targets, 64 files and 128 KiB
of Swift source across the selection, including edits. Bind each
selected path exactly once in any order. Paths must be relative with
no hidden or empty components, aliases, manifest names or URL escapes.
Files within a module must have distinct basenames. Use `update(_:in:)`
for an edit. A change in file membership, imports between targets,
product or root requires a new selection.

### Host-resolved Swift packages

A native host can use `WasmPackageSession.ResolvedSelection` to link
a scalar library, command or SwiftUI snapshot against other source
packages in memory. Supply the resolution and select a named product. FTLS never fetches dependencies, runs
Package.swift or starts a plugin. The Worker uses the local API and
cannot yet consume these grants.

1. Create one `SourcePackage` per package, with its lowercase identity,
   immutable revision, manifest and inventory of Swift paths. Include
   the SHA-256 of the raw manifest and an input digest for that package.
2. Issue one `LibraryGrant` per selected dependency from the host's
   trusted resolution. Use the exact HTTPS URL, pinned stable release,
   allowed product names and ordered roots. Supply each granted target's
   direct module names in declaration order and package-relative paths
   in UTF-8 order. A product edge expands to its roots. Transitive
   modules remain private.
3. Construct the selection. Check the returned module list against
   the host's own selection and revision before reading any files.
   Deliver exactly those sources grouped by package. Include the
   same revision and input digest in each delivery.
4. Compile with the actual compiler and runtime digests. Offer the
   previous successful build's `dependencies` only within the same
   authorization. A changed dependency invalidates its consumers.
   Preserve the installed guest until the new build and the host's
   final revision and cancellation checks all succeed.

```swift
import FTLS

func buildLibrary(
    root: WasmPackageSession.SourcePackage,
    product: String,
    libraries: [WasmPackageSession.LibraryGrant],
    tools: WasmPackageSession.ToolchainDigests,
    previous: WasmPackageSession.DependencyCache?,
    load: (WasmPackageSession.ResolvedSelection) throws
        -> [WasmPackageSession.ResolvedSelection.Delivery]
) throws -> WasmPackageSession.Build {
    let request = try WasmPackageSession.ResolvedSelection(
        root: root, product: product, libraries: libraries)
    let deliveries = try load(request)
    return try request.compile(deliveries, toolchain: tools, reusing: previous)
}
```

For each package independently, hash the raw manifest with SHA-256.
Also compute the input SHA-256 over the bytes below. Compute it on
the trusted snapshot, then verify it again on delivery.

- Start with ASCII `FTLSINPUT`, one byte `0x01` and a little-endian
  UInt32 record count. Include one `Package.swift` and the selected
  files, including empty files.
- Encode each record as four fields in order. Use package identity,
  relative path, kind (`manifest`, `swift` or `resource`) and contents.
  Prefix each with its byte count as a little-endian UInt32. Use
  exact UTF-8 for text and preserve the original file bytes.
- Reject duplicate and aliased paths across all kinds before hashing.
  Sort by identity, path and kind using unsigned lexicographic byte
  comparisons of the original fields without their length prefixes.

FTLS compares supplied tokens and exact source bytes on cache reuse.
It cannot verify a revision or authenticate a digest. Each package
gets a virtual directory named after its identity for diagnostics.

This API accepts Swift tools 6.2 manifests in Swift 6 mode with
literal `.package(url:exact:)` or `.package(url:from:)` dependencies
and explicit `.product(name:package:)` edges. Use simple HTTPS paths
and three decimal version components. A `from:` range ends before
the next major version, including for 0.x. The compiler checks a
single release against every incoming requirement. It accepts up
to four packages including the root, 512 KiB of metadata and the
existing eight-module, 64-file and 128 KiB selected source limits.

The default output kind is `.library`. To select an executable,
pass `kind: .command` or `kind: .snapshotView` before `libraries:`.
Pass grants only for dependencies reached by that product. Inspect
`platforms` and `unassignedPaths` on the returned selection. A host
can supply `withheldPaths: ["Editor.swift"]` on a source package,
omitting it from `paths`. A target that includes the root directory
must exclude this file explicitly. Unassigned files never grant reads.

The resolved API reserves the WASI SDK module names and public
library modules of Isomer 0.87.1 and Shaker ddacb46d. A source target
named `Foundation`, `SwiftUI` or `ShakerMedia` is refused at its
declaration, including case variants and private dependencies.
Stock SwiftPM accepted all three in a source dependency. Both
compilers reserve `Swift` for the standard library. A product can use one of
those names if its modules are distinct. Reservation alone does
not make a module available to `canImport`.

#### Updating SDK module reservations

When changing the Shaker or Isomer pin, check the proposed full
Shaker revision from the FTLS repository root. Use local checkouts
that have the Shaker commit and the corresponding Isomer tag.

```sh
swift Tools/CheckSourceModules.swift ../shaker \
    ddacb46de1261663fd4035785cbccd81aa079086 ../isomer
```

Replace the SHA above with the proposed revision. The check reads
the Isomer version from that commit's MODULE.bazel, then reads both
Package.swift files from Git without executing them. The generated
file records both pins, so a changed pin fails even if the module
set stays the same. Review the declarations, append `--write` to
regenerate `Sources/FTLS/ReservedLibraryModules.swift`, rerun the
check without `--write` and update the example SHA. Review new
declaration forms before extending the tool. The WASI module names
come from the compiler's SDK inventory.

Only public scalar functions cross modules. Package-scoped access,
resources, SDK binaries and macros are outside this API. Use the
local package API for resource copies.

### Native SDK linkage experiment

[The prelinked profile trial](Tools/SDKProfile/README.md) compiles
ordinary Swift calls to a quaternion initializer and a rotation method.
The native compiler emits a small Wasm client that imports those
functions and memory from a pinned base. This path is internal.

[The private trial](Tools/SDKLeaves/README.md) links three functions
from a pinned CoreGraphics Wasm archive into FTLS output. The stock
compiler describes the SDK offline. The native FTLS compiler resolves
the calls in memory. This experiment has no public package or Worker
entry point. It does not enable any additional imports.

### SDK geometry in package snapshots

The WASI package reader uses the module inventory for the supported
part of Isomer's SDK. `canImport` tests module presence. It does not
check whether FTLS implements a declaration. Package modules cannot
replace reserved SDK names. This is stricter than stock Swift,
which can let a package module shadow CoreGraphics. SwiftUI remains
a snapshot host capability.

With `import SwiftUI`, a package screen may also import CoreGraphics
directly or through Foundation. State initialized with
`CoreGraphics.CGSize.zero` and stored layout constants annotated
`CoreGraphics.CGFloat` use the same built-in lowering as unqualified
geometry. For example, this declaration uses Foundation's re-export.

```swift
import SwiftUI
import Foundation

struct Board: View {
    @State private var drag: CoreGraphics.CGSize = .zero
    private let inset: CoreGraphics.CGFloat = 6.125
    var body: some View {
        Button("Tile") { drag = .zero }.offset(x: drag.width, y: inset)
    }
}
```

Both dimensions are binary64 on wasm32. No SDK archive is
linked. Foundation objects, networking, arbitrary numeric overloads
and implicit conversion of typed variables remain unsupported.

`WasmPackageSession.sdkIdentity` identifies the SDK tag and SHA-256.
The optional Worker check with `FTLS_SHAKER_ROOT` verifies that mapping
against Shaker's pinned Isomer release. Keep that tag in the adjacent
Isomer checkout or point `FTLS_ISOMER_ROOT` at a local checkout with
the tag. The check reads the release's MODULE.bazel without fetching.

### Reuse a checked library after an edit

A host can rebind a whole selection after an edit and offer the last
successful build's library objects. Pass SHA-256 digests of the exact
compiler and runtime including its SDK. Keep both digests under host
control.

```swift
let digests = try WasmPackageSession.ToolchainDigests(
    compiler: compilerSHA256, runtime: runtimeSHA256)
var initial = try selected.makeSession(sources: sources, toolchain: digests)
let good = try initial.compile()
var next = try editedSelection.makeSession(
    sources: editedSources, toolchain: digests, reusing: good.dependencies)
let built = try next.compile()
print(built.reusedDependencies)
```

The host validates every new selection and supplies every selected
source. A matching library skips parsing on that session's first
compile. A changed source, import, link slot, compiler, runtime or
flag invalidates affected objects and their importers. Use
`built.reusedDependencies` for hits in build order. Keep the old
image and cache until the replacement succeeds and passes the
revision check. Discard the cache when access to the project ends,
since it retains source bytes. This API is in memory only.

### Select a literal local product

Selection takes no manifest text. The host owns package resolution, folder
access including symlink checks, and the final revision and content check
before activating a staged build. Keep the last working instance until
the replacement validates. This path never invokes SwiftPM or a compiler
as a subprocess.

With the project inventory and manifest already in memory you can
derive that same selection for a literal local package.

```swift
import FTLS

func openScoreKit(manifest: SourceFile, allPaths: [String], files: [SourceFile],
                  host: WasmPackageSession.Selection) throws -> WasmPackageSession {
    let description = try WasmPackageSession.Manifest(manifest, paths: allPaths)
    let selected = try description.selection(package: "demo", product: "ScoreKit", kind: .library)
    return try selected.makeSession(sources: files, matching: host)
}
```

Pass the complete path inventory under Sources and Tests, including
unselected products and tests. The host controls access and must verify
that inventory. Request bytes only for the chosen closure. Use the host's
package identity, which can differ from the package display name.
Inspect `products` to see which targets each product needs. Select an executable
as a SwiftUI snapshot or a [command](#run-a-package-command). Both
paths check the entry point when compiling.

This reader accepts the Swift tools header `// swift-tools-version: 6.2`,
`import PackageDescription` and one literal `let package = Package(...)`.
Use the argument order in [ScoreKit](Tests/WasmPackage/Package.swift).
Use ASCII text, LF or CRLF, optional line comments, ordinary name
literals and arrays. Declare a `.library` with one to eight targets
or an `.executable` with one. Use `.target`, `.executableTarget` or
`.testTarget` with a name and optional array of local library names.
A test target may also list local executables directly. FTLS checks
these edges when reading the manifest. It cannot run tests yet. Test sources
stay outside the selected product. Duplicate dependencies and library
dependencies on executable targets are refused.
Give each executable exactly one explicit product. Other declarations,
directives, package dependencies, resource processing, settings,
macros and computed expressions are refused.

An optional `platforms: [.macOS(.v14), .iOS(.v17)]` can follow
the package name. Accept one or both platforms in either order.
The integer version members cover macOS 11 through 15 and 26,
and iOS 8 through 18 and 26. Strings, fractional versions and
repeated platforms are refused. Compare `Manifest.platforms`
separately from the Swift selection. The browser includes these
values in `selection.platforms` when present, for example
`[{name:"macos", version:"14.0"}, {name:"ios", version:"17.0"}]`.
The Wasm compiler checks that the list is unchanged on compile.

Apple minimums do not enable APIs or confer general availability
support. Scalar `@available` and `#available` are refused. The
existing SwiftUI snapshot path accepts a limited availability
guard in View extensions. The wildcard covers Wasm, so the
Apple-only list still takes the first arm.

The manifest is limited to 64 KiB and uses a fixed grammar. It can
declare up to 32 products and 32 targets. A selection must fit eight
distinct modules across all roots and transitive dependencies.
`Manifest.products` lists the selectable products. Inspect
`withheldTargets` and `withheldProducts` for the names and diagnostics
of larger declarations. Asking for a withheld product returns its
diagnostic before any source or resource reads. Missing dependencies,
cycles, invalid ownership and duplicate names still invalidate the
whole manifest. Source path lists allow 64 entries and resource copy
rules allow 128 per target. Other lists hold up to eight entries.
Names contain 1 to 128 ASCII letters, digits, underscores
or hyphens. Use identifier components for module and folder names.
The filename stem also allows a plus sign. Use up to 64 Swift paths including withheld files.
The selected files still have the 128 KiB source budget above.

### Local target paths

For a literal package, pass the complete set of Swift source paths
including tests and unselected targets. Leave the manifest itself
out of the list. By default use Sources/Module and Tests/TestModule.
The optional target arguments after dependencies are `path`, `exclude`
and `sources`, in that order. The target directory is relative to the
package. Both lists are relative to that directory. An entry can
name a file or a subtree. A single dot denotes the current directory.
For example, this target uses the root and leaves the test sources
for a separate test target.

```swift
.target(name: "Game", path: ".", exclude: ["Tests", "Editor.swift"])
```

Use this example only when both excluded entries exist in the inventory.
A root target also owns Swift files under Tests unless its lists or a
narrower path keep them out. Exclusions win over explicit inclusions.
Targets may share a directory if their file sets are disjoint. The
reader rejects a missing entry, repeated or overlapping entries within
a list, a target left with no files, or a file claimed by two targets.
It does no filesystem discovery or path normalization.

Check `Manifest.unassignedPaths` against the host's expected list of
unowned files, such as a separate Editor.swift. The Worker includes
`selection.unassignedPaths` when nonempty and checks it again before
compiling. Files belonging to an unselected target still have an owner.
Grant text only for the selected targets.

### Copied resources

To enable literal resource rules, use
`Manifest(_:paths:withheldPaths:resourcePaths:)`. Give the Worker
the same `resourcePaths` and optional `withheldPaths` on the project.
Supply separate project-relative lists of Swift and resource files
from one snapshot. Check file kinds and reject symlinks in the host.
Only a root `Editor.swift` can be withheld. Keep it out of `paths`
and exclude it explicitly from any containing target.

Use `resources: [.copy("Assets/Icons")]` after the source arguments
on a target. A rule names a file or a directory relative to that
target. In this example a file at `Assets/Icons/Sun.png` has the
bundle destination `Icons/Sun.png`. Provide the names of individual
files, including nested files. List up to 1,024 distinct, project-relative
non-Swift paths. In Swift, read `manifest.unclaimedPaths`. The Worker
includes `unclaimedPaths` when the list is nonempty.
A README or a file with an unsupported name outside all copy rules
requires no read permission. The host must include hidden children
of copied folders or refuse the copy. FTLS rejects hidden files there
by name. A package may claim at most 128 resource files. Swift sources
as resources, localized directories, missing copies, overlapping
ownership and ambiguous destinations are refused. Check for case and
Unicode normalization conflicts among the copies in each bundle.

Check `selection.resources` before granting access. Each entry has
`target`, project-relative `root` and `path`, and bundle-relative
`destination`. The Worker omits the list when empty.

For each selected file supply one `ResourceInput(target:path:bytes:)`
with the exact spelling of its original path. Use
`makeSession(sources:resources:)` and keep `Build.resources` with
`Build.bytes`. Bind a new session on a resource edit. The cache checks
the original bytes and identities before it reuses a dependency.

When the Worker selects copies, its deferred loader receives both
the Swift paths and the copy list. Return `{files, resources}` instead
of a file array. Each input resource has `target`, original `path` and
`data` in standard padded base64. The same object works as the third
argument of `compileProduct`. On success `result.resources` lists
`package`, `target`, bundle-relative `path` and base64 `data`.
Publish these files and the image together after checking the revision.
A failed or stale edit must leave both parts of the old build active.

The [Swatches package](Tools/BrowserWorker/Swatches/Package.swift)
uses the same manifest and resource files in native and browser checks.
Copies for all selected targets share one 2 MiB budget, measured in
decoded bytes. A larger single file gives `resource file exceeds 2 MiB`.
The aggregate diagnostic is `resources exceed 2 MiB in total`. The
host keeps the copies. No filesystem is mapped into Wasm.

The internal package checker resolves `Bundle.module` in the declaring
target with `import Foundation`. It checks `url(forResource:withExtension:)`
with an optional `subdirectory:` argument and the throwing String
initializer `String(contentsOf:encoding:)` with `.utf8`. Only immutable
copies are visible. A missing file gives nil. Invalid UTF-8 makes the
read fail, so `try?` yields nil. The Swift code chooses its own fallback.
The checker refuses ambiguous paths and byte order marks. It checks
the remaining 65,504-byte image text budget before decoding and
reports `exceeds the image data budget` for a larger read. A command
may use `import Reading` and `print(Chapter.heading)` if Reading is
a direct dependency with no dependencies of its own, imports
Foundation and supplies the checked static String property in a public
enum. With that import in the screen file, a SwiftUI snapshot can
use `Text(Chapter.heading)` or `Text(verbatim: Chapter.heading)`.
Both display the String verbatim, including Markdown punctuation.
The snapshot allows 32,768 bytes per label and 49,152 bytes in total.
The host must publish the resulting image and its resources together.
Standalone library products cannot export these getters yet.

### Browser package selection

For the [browser Worker](Tools/BrowserWorker/README.md), give
`FTLSCompiler` the same inputs in two calls. Use a stable copy of
the manifest and the complete inventory at one edit.

```js
const project = {
    version: 1, identity: "demo", product: "ScoreKit", output: "library",
    manifest: manifestText, paths: allSwiftPaths
}
const {selection, diagnostic} = await compiler.describeProduct(project)
if (selection) {
    const files = await grant(selection) // [{path, source}, …]
    const result = await compiler.compileProduct(project, selection, files)
    // result.wasm or result.diagnostic
}
```

Choose `library` for linked Wasm that exports root functions,
`snapshot` for a SwiftUI executable or `command` for main.swift.
The library returns a complete Wasm image. The returned selection
repeats the four identity fields and gives `targets` in build order.
Each has `name`, direct `dependencies` and `paths`. For multiple
roots, `roots` lists the target names in declaration order, which
can differ from build order. A single root defaults to the last target.

Before granting any text, compare the entire selection with your
approved graph. Supply only its paths, exactly once. The Worker
checks the selection again. A file with changed text can still have
the same path. The host owns the text and revision check.

To defer reading files until the Worker validates the selection, pass
a loader as the third argument to `compileProduct`. For example,
`async paths => readApprovedFiles(paths)` must return one
`{path, source}` per selected path. A disagreement about ordered
roots, direct edges or membership stops the call before the loader runs.

Optional compile settings are `{typeChecking: "explicit", fuel: 1000000}`.
The other checking mode is `"fast"`. Library fuel resets on each
call. The UTF-8 request limit is 512 KiB including separators and
the repeated selection. Decoded resource bytes have a separate limit. The smaller manifest and source budgets
still apply. The resolved `compilePackage` API remains available.

A compiler returns candidates. The host keeps the active guest and
state, and must reject stale replies. This example prepares a module
for a later handover. Supply an independent grant function for each
edit and invalidate pending edits on project close or access changes.

```js
let revision = 0
let active
async function rebuild(project, grant) {
    const edit = ++revision
    try {
        const {selection, diagnostic} = await compiler.describeProduct(project)
        if (edit !== revision) return
        if (!selection) return {diagnostic}
        // Compare with the host graph before supplying any text.
        const files = await grant(selection, edit)
        if (edit !== revision) return
        const result = await compiler.compileProduct(project, selection, files)
        if (edit !== revision) return
        if (!result.wasm) return {diagnostic: result.diagnostic}
        const guest = await WebAssembly.compile(result.wasm)
        if (WebAssembly.Module.imports(guest).length) throw Error("Unexpected import")
        if (edit === revision) active = guest
    } catch (error) {
        if (edit === revision) throw error
    }
}
```

An edit that fails or is overtaken leaves the last good module
intact. Validate a new instance and migrate state before publishing
it. Closing the compiler rejects outstanding requests. The dedicated
Worker loads the bundled reactor once. Its Wasm imports give the
compiler no access to files, storage, network or the page. The host
script uses the browser's fetch API at startup. Treat that script
as trusted application code. No project code runs during compilation.

For an already trusted graph with dynamic membership, construct a session
directly as below.

```swift
import FTLS

let path = "Sources/Arithmetic/Add.swift"
var package = try WasmPackageSession(
    product: .init(package: "scores", name: "ScoreKit", target: "GameLogic"),
    targets: [
        .init("GameLogic", dependencies: ["Arithmetic"], sources: [
            .init(name: "Sources/GameLogic/Score.swift", source: """
                import Arithmetic
                public func score(_ n: Int32) -> Int32 { Arithmetic.add(n, by: 2) }
                """)
        ]),
        .init("Arithmetic", sources: [
            .init(name: path, source: "public func add(_ n: Int32, by d: Int32) -> Int32 { n + d }")
        ]),
    ])
let original = try package.compile()
try package.update(.init(name: path, source:
    "public func add(_ n: Int32, by d: Int32) -> Int32 { n + d + 1 }"), in: "Arithmetic")
let edited = try package.compile()
```

Each build contains one import-free Wasm module in `bytes` and per-target
metrics in dependency order. Only the roots' public functions are exported.
The supported cross-module API is non-overloaded, nonthrowing free functions
with scalar arguments and scalar or Void results. Public default arguments,
public types, Foundation imports and batch adapters are unsupported.
Body edits can reuse callers. Changed labels, signatures and function
positions invalidate cached calls. After a diagnostic, `lastSuccessfulBuild`
still holds the previous image. Start a new session for a changed graph.

For a [shared screen](Documentation/SharedViews.md), pass
`product: .init(package: "demo", name: "Counter", target: "TapApp", kind: .snapshotView)`.
Put one `@main` App and its screen in one file or in separate files.
Only its WindowGroup selects the live root. A read-only screen
needs no state. Each file can end with one `#Preview { Card() }`
or `#Preview("Name") { NavigationStack { Card() } }`. A preview
can also occupy its own file with `import SwiftUI`. Use a plain
name and a zero-argument local view. FTLS checks this syntax and
the view body without expanding a macro or displaying the preview.
Other scene shapes, preview arguments and traits are unsupported.

The snapshot parser uses these answers on Wasm. A companion with
no active declarations other than imports may only use the first
two rows. Conditions allow parentheses, `!`, `&&` and `||`.

| Test | Answer |
| --- | --- |
| `os(Name)` | True for WASI. False for Linux, Windows, macOS, iOS, tvOS, watchOS, visionOS, Android, FreeBSD and OpenBSD. |
| `canImport(Name)` | True for Swift, SwiftUI and directly selected library dependencies. False for other simple names. |
| `arch(Name)` | True for wasm32 only. |
| Bare flag or Boolean | True for SWIFT_PACKAGE and true. False for false and other flags. |

An unlisted OS cannot justify omitting a companion. In a file
with active declarations it compares unequal to WASI. There is no
SDK search, version comparison or module loading in these tests.

The screen can import a direct library dependency and use a public unary
function in a scalar button action. Only memory, the plan and the actions
are visible to the host. The [browser Worker](Tools/BrowserWorker/README.md#resolved-swiftui-packages)
accepts the same resolved targets through `compilePackage`.

Run `swift run Benchmarks --wasm-package-only` to compare the
[two-target package](Tests/WasmPackage) with stock Swift in Node.

### Run a package command

For an executable product, choose `kind: .command` in Swift or
`output: "command"` in the browser. Use the same selection and file
checks as for a library. Here main.swift calls a function in a
direct dependency.

```swift
import Rules
print("Points")
print(score(-5))
```

Only main.swift can contain statements. Put imports and scalar
functions first. Use up to 128 statements, counting each print
and each input statement in both branches. An input statement
can have an optional else. Its arms contain only print calls.

```swift
print("Enter your name")
if let name = readLine() {
    print("Hello, " + name + "!")
}
```

Each print takes one signed wasm32 Int expression or a string
and appends LF. Join string literals and the current line with
`+`. Ordinary, raw and multiline literals are decoded before
counting their bytes. Interpolation is unsupported. Reserve the
normalized UTF-8 length plus LF for static strings and twelve
bytes for each Int. A static reservation above 65,504 bytes fails
compilation. A failed edit leaves the last good build available.

Instantiate a fresh guest for each run. It exports `memory` and
`_start` with no parameters or result. Commands with input use
14 fixed 64 KiB pages. All others use one. The only imports are
WASI Preview 1 `fd_write` for print and `fd_read` for input, each
only when used. No files, arguments, environment or clock.

* Read at most 196,608 bytes total from descriptor 0. Count raw
  bytes including CR and LF. A short read continues. Zero means
  EOF. Only a read that needs more data at the limit requests a
  one-byte probe. Any byte there traps. An earlier completed line
  can still succeed even if more data is waiting.
* Strip LF and any immediately preceding CR. A blank line gives
  an empty string. Deliver an unterminated last line once. After
  EOF, readLine stays nil for this run. This differs from stock
  Swift on an interactive terminal, which may read again.
* Write at most 65,504 UTF-8 bytes including line endings to
  descriptor 1. The guest checks the whole print before emitting
  any of it. Earlier output reaches the host before a read. Short
  writes may split UTF-8 scalars. Accumulate bytes before decoding.

An errno, excess byte count, stalled write, exhausted fuel or
repeated start traps. For input commands the Swift Build and
Worker reply supply `commandStatusOffset`. Only after a trap,
check this offset is present and in bounds and read **one byte**
from that instance. Value 1 suggests too much input and 2 too
much output. Anything else, including zero or an absent offset,
means an ordinary trap. Treat the byte only as a diagnostic hint.
It cannot authenticate a guest or override host cancellation.

## Check integer contracts

Try `.build/debug/swiftc --prove --timings Tests/Proofs/Channels.swift -o /tmp/Channels.wasm`.
The [experimental proof plugin](Documentation/Proofs.md) checks input and
output ranges and arithmetic safety on supported paths. Ordinary Swift
ignores the directives. Only annotated functions are checked and their
input ranges are assumptions. Use `--proof-policy Channels.ftls` to check
separately reviewed typed contracts, even if the Swift files have no
directives. The [clamp cases](Documentation/Proofs.md#specify-what-a-clamp-actually-returns)
also check that every in-range input passes through unchanged.

## Choose a parser

`Compiler()` uses the native streaming lexer and precedence-climbing parser.
To compare against SwiftSyntax, depend on the separate package in
`Reference/`, import `FTLSParser` alongside `FTLS` and pass
`Compiler(parser: SwiftSyntaxParser())`. The parser injection API is unchanged.
Run `swift test --package-path Reference` to compare ASTs, locations, rejection
cases and generated Wasm. Neither the root package nor Bazel resolves SwiftSyntax.

## Stream edits

`swiftc --server` reads one JSON object per line. Each request applies a
reset, removals and source replacements in that order, then compiles the
result. New names in one request are added in sorted order. Edits survive
errors so the next request can fix a single file.

```json
{"id":"1","sources":{"A.swift":"func f() -> Int32 { 4 }"}}
{"id":"2","sources":{"A.swift":"func f() -> Int32 { 5 }"}}
{"id":"3","remove":["A.swift"]}
{"id":"4","reset":true,"sources":{"B.swift":"func g() -> Bool { true }"}}
```

Each response echoes the optional string ID. Success includes base64
`wasm` and `metrics`. Source errors include `diagnostic`. Invalid requests
include `error`. This is a sequential local protocol. Use separate processes
or sessions for independent workspaces. The optional request field
`target` accepts `wasm`, `arm64-macos` or `arm64-linux` and defaults to
the server's command-line target. Native replies use `object` in place of
`wasm`. Switching targets discards cached bodies and retains parsed trees.

## Build and test

SwiftPM and Bazel share sources. Bazelisk reads the pinned Bazel version.
The Bazel module uses rules_swift and rules_swift_package_manager with
the root SwiftPM lockfile. Run the build systems sequentially because
package resolution can wait on SwiftPM's workspace lock.

```sh
swift test
bazel build //:FTLS //:swiftc //:Benchmarks
bazel test //...
swift Tools/CI.swift
```

The last command exercises both builds, including the CLI, server,
official Swift reference programs and independent Wasm execution with
Node. It also uses WABT's `wasm-validate` when installed. Keep the official
`swiftc` on PATH and invoke FTLS by its explicit path. See
[benchmarks](Documentation/Benchmarks.md), [language and design](Documentation/Architecture.md)
and [progress](Progress.md).

The native comparison runs FTLS on its supported numeric Swift subset
with its optimizer on and off. Official Swift compiles the same generated
functions with `-Onone` and `-O`. Other compilers receive equivalent
wrapping arithmetic in their own languages. See the benchmark tables
for the exact modes and output formats. The separate runtime comparison
checks each result before reporting execution time.

## License

FTLS is licensed under [Apache-2.0](LICENSE).
