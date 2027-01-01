# FTLS roadmap

The immediate goal is to build and run unchanged Swift applications.
Prioritize Swift features that block Visor, especially those also used
by Isomer and Shaker. Defer compiler and generated-code optimization
while these features are missing.

## One Swift package across hosts

Use the same project directory, manifest and Swift sources in each build.
A native build can use the Apple SDK. A distribution build selects the
Apple or Isomer toolchain in Bazel. Inside Shaker, compile in memory and
link the selected Isomer modules to the Wasm guest. Keep unsupported
features visible in diagnostics and retain the working guest on a failed edit.

1. Start from a [resolved product](Progress.md#resolved-swift-package-targets-in-one-wasm-image).
   Track per-target edits and link scalar library calls in a single Wasm
   image. Compare incremental results byte for byte with clean builds.
   [Validate the host selection](Progress.md#validate-a-resolved-wasm-product-before-binding-sources)
   before granting sources and compare direct edges as well as file sets.
   The [literal reader](Progress.md#read-a-local-package-description-in-memory)
   handles local products. A [browser Worker](Progress.md#select-and-compile-a-local-package-in-a-worker)
   can check the description and compile the selected source files.
   [Native platform minimums](Progress.md#read-minimum-apple-platform-versions)
   are metadata. [Package commands](Progress.md#link-a-package-command-with-stdout)
   support [bounded stdin and stdout](Progress.md#read-bounded-command-input).
   [App launch and preview validation](Progress.md#choose-the-window-from-the-app-entry)
   are separate. [Reuse compiled libraries](Progress.md#reuse-local-wasm-libraries-across-selections)
   in a newly validated local selection. [Local target paths](Progress.md#local-target-paths)
   separate source ownership from permission to read. Select [multiple library
   roots](Progress.md#multiple-library-roots) in memory. The [browser Worker](Progress.md#ordered-library-roots-in-the-worker)
   validates the same selections before reading sources. Resolve
   [copy rules](Progress.md#select-copied-resource-names) before asking
   for bytes. Publish [resources with the image](Progress.md#bind-resources-to-compiled-products).
   [Compare copied products](Progress.md#check-copied-files-across-hosts)
   across hosts. [Check bundled text](Progress.md#check-computed-bundle-text)
   in a library. [Import the values](Progress.md#import-immutable-text-into-a-command)
   in a command. [Report unclaimed files](Progress.md#separate-the-inventory-from-copied-files)
   apart from the selected copies. [Show imported String values](Progress.md#display-imported-bundle-text-in-snapshots)
   in SwiftUI snapshots. [Select small graphs](Progress.md#select-a-small-graph-from-a-larger-manifest)
   from manifests with up to 32 products and 32 targets. [Validate test
   dependencies on executables](Progress.md#allow-a-test-target-to-depend-on-an-executable).
   [Check geometry](Progress.md#check-sdk-geometry-in-package-snapshots)
   through Foundation's CoreGraphics re-export. [Withhold oversized
   products](Progress.md#withhold-only-oversized-products-and-targets)
   while selecting smaller ones. [Bind source libraries](Progress.md#bind-host-resolved-swift-source-libraries)
   to a native host's resolution and [select commands and snapshots](Progress.md#select-executables-from-host-resolved-packages)
   from the resolved graph. Shaker independently matched the input
   digest fixture. Verify stale responses and state preservation
   with Shaker before exposing a Worker API. The first [prelinked
   profile](Tools/SDKProfile/README.md) imports two geometry calls into
   a native FTLS trial. A [static value profile](Tools/SDKProfile/README.md#read-an-owned-value-from-a-swift-static)
   calls the provider's addressor and copies the result with typed Swift
   operations. The [owned method trial](Tools/SDKProfile/README.md#applying-a-finish-to-a-copy)
   preserves the original across two layer edits and checks both destruction
   orders and allocation balance. A [scoped callback trial](Tools/SDKProfile/README.md#scoped-sdk-callbacks)
   exercises nonescaping calls and captured values. The [SDK generator](Tools/SDKProfile/README.md#generate-sdk-families)
   covers typed calls and reports refusals by module. The [Studio trial](Tools/SDKProfile/README.md#compile-a-studio-starter)
   compiles Reading room from pinned Shaker source and checks both full
   trees against stock Swift. Next record the stock LivingRoom frame and
   Isomer surface on WASI from the resolved Examples package. Review
   stored main-actor closures before implementing retained poses. Keep
   ScenePlayer and the three full scene applications separate.
   Keep the standalone
   [leaf comparison](Tools/SDKLeaves/README.md) separate until the
   profile can replace it. The app entry still needs ScenePlayer.
   After Shaker's 0.76 draft, select
   a test target independently and execute supported Swift Testing
   assertions in Wasm.
   Retire `TextChecker` once library code can pass String and optional
   values through ordinary calls. Resolve `Bundle.module.url` and
   `String(contentsOf:encoding:)` as imported functions over the
   immutable copies and compile them through the same path as other
   calls. [Locate unsupported getters](Progress.md#locate-unsupported-bundle-getters)
   at the expression that stopped the checker. Keep the current
   evaluator limited to its checked subset.
2. [Link view actions to library targets](Documentation/SharedViews.md).
   [Run a resolved project in a Worker](Tools/BrowserWorker/README.md#resolved-swiftui-packages).
   Keep native and Wasm-hosted guest bytes in sync as package support grows.
3. Read static Package.swift declarations and list products before compiling.
   Let the host supply pinned dependencies and grant workspace directories.
   Check package identities, imports and cycles. Keep manifest execution
   outside the untrusted compiler worker.
4. Add target build conditions, resources and SDK modules. Broaden the
   interface beyond scalars as real packages require. Check a project with
   system SwiftUI and with Isomer before changing the default compiler.

A Wasm build of FTLS can be bootstrapped by stock Swift. Track self-hosting
separately by compiling FTLSCore and FTLS using FTLS itself and running the
resulting compiler against the same fixtures. The [bootstrap check](Progress.md#compiler-bootstrap-baseline)
points first to user-defined protocol conformances and UInt32 raw
enums. Track borrowing, noncopyable storage and nonescaping closures
in the front end against the original source files.

## Swift applications and Shaker

1. **Build VisorHeadless on Linux ARM64.** Use the pinned Bazel graph
   and the FTLS toolchain. Record the first failure on each new revision.
   Choose the next feature from the [module blockers](Progress.md#full-module-blockers-at-visor-cc182ca2)
   and recheck it on the active pin. Count an implementation only when
   its object is linked. Audit module emission separately. The goal is
   for FTLS to emit every Visor-owned implementation and module, with
   stock SDK and dependency work identified explicitly. Then extend the
   same checks to the other Visor apps and platform targets.

   Use [explicit primary files](Documentation/Applications.md#visorservices-with-explicit-primary-files)
   to bring more of VisorServices across the ABI boundary. The linked
   Linux ARM64 headless build at the earlier pin covers the 126-file
   protocol module. The [clean run](Progress.md#clean-application-verification)
   on Visor `0e0ab3e1` linked 125 of 130 protocol files through
   FTLS and 140 of 343 across the application. The [new baseline](Progress.md#visorheadless-at-fb1113e8)
   at `fb1113e8` links 113 of 345. The [internal String getter](Progress.md#internal-string-getters-across-swift-primary-files)
   raises this to 114 of 345. [Internal payload enum entry points](Progress.md#internal-payload-enum-entry-points)
   bring 23 more protocol files across, for 137 of 345.
   [Boolean tuple switches](Progress.md#boolean-tuple-switches-in-local-bindings)
   and [optional String getters](Progress.md#optional-string-getters-on-mixed-records)
   let FTLS link `AgentProxyEntryInfo`, reaching 138 of 345.
   [Optional record fields](Progress.md#optional-record-fields-alongside-packed-enums-on-linux-arm64)
   bring both settings files across, reaching 140 of 345. Stock Swift
   still emits all nine modules. Keep first reads alongside the ordered
   chat, turn, Inspector, model refusal and sign-in states.
   The [box settings baseline](Progress.md#visorheadless-at-a382febf)
   at `a382febf` starts at 138 of 348 with the two changed settings
   files back on stock. [Optional String arrays in packed records](Progress.md#optional-string-arrays-in-packed-records)
   restore both files, reaching 140 of 348.
   Use the [remaining module blockers](Progress.md#remaining-module-blockers-at-visor-fb1113e8)
   to prioritize default methods and witness calls.
   Report files supplying only protocol
   descriptors separately from files supplying method bodies.
   Check default argument calls across primary files when moving a type.

   The [protocol descriptor check](Progress.md#standalone-visorservices-check)
   exercises two main-actor protocols with conformances built by stock Swift.
   The [linked app](Progress.md#protocol-metadata-in-visorheadless) used
   FTLS for 140 implementations and two protocol declarations out of 348 files.
   [Callback requirements](Progress.md#visorservices-callback-requirements)
   add two more declarations. [Protocol extension defaults](Progress.md#protocol-extension-defaults-in-visorservices)
   let a stock conformer use a default emitted by FTLS. The
   [borrowed getter](Progress.md#borrowed-protocol-getters) exercises
   the opposite call direction on inline, boxed and class conformers.
   [Linked text cleanup](Progress.md#linked-visor-text-cleanup) reaches
   142 implementations plus four descriptor-only files out of 348.
   [Main-actor getters](Progress.md#main-actor-getters) preserve isolation
   in the caller's Swift interface. A [class-bound reader](Progress.md#class-bound-getters)
   can call `hasVPN` on VisorNetworkService. Compiling the containing
   AgentServerConnection still requires classes and stored services.
   [SessionStarting](Progress.md#stored-boolean-records-in-visorclient)
   exercises static storage and two packed Boolean fields.
   [ContainerDisk](Progress.md#containerdisk-in-visorheadless) brings
   VisorProtocol to 125 of 135 files and the app to 144 implementations
   plus four descriptor-only files out of 348.
   [ContainerBox](Progress.md#containerbox-in-visorheadless) brings
   VisorProtocol to 126 of 135 and the app to 145 implementations.
   [AgentProgramChoice](Progress.md#agentprogramchoice-in-visorheadless)
   brings VisorProtocol to 127 of 135 and the app to 146 implementations.
   Compare test names, skips and reasons alongside the failure count.
   The [borrowed Envelope getter](Progress.md#borrowed-envelope-getter-on-linux-arm64)
   is callable from Swift using the mixed application's objects.
   Coverage remains at 146 implementations and four descriptor-only
   files. Verify the application link as each remaining file moves.
   The [ContainerBoxes checks](Progress.md#containerboxes-in-the-protocol-module)
   exercise the unchanged validator and both sides of its JSON
   boundary in a standalone mixed module. Keep this separate from
   the linked application count. The [ContainerAgentProgram check](Progress.md#containeragentprogram-in-the-protocol-module)
   brings that standalone module to 131 of 135. The [ContainerStatus check](Progress.md#containerstatus-in-the-protocol-module)
   reaches 133 of 135. [ServerControls and its JSON extension](Progress.md#all-135-visorprotocol-files-in-a-standalone-object)
   complete the standalone object. The [Bazel link](Progress.md#whole-visorprotocol-in-visorheadless-at-a382febf)
   includes all 135 original protocol files in one FTLS object
   and reaches 154 implementations plus four descriptor-only files.
   Stock Swift still imports the FTLS interface as a binary module.
   The [eight VisorServices probes](Progress.md#remaining-visorservices-files-at-a382febf)
   led to [default getters and forwarding](Progress.md#socket-protocol-defaults).
   [Settings methods](Progress.md#linked-visorsettingsservice),
   [SSH error equality](Progress.md#visorsshservice-and-synthesized-error-equality)
   [HTTP defaults](Progress.md#visorhttpservice-defaults),
   [VisorNotificationHandler](Progress.md#linked-visornotificationhandler)
   and [VisorHost](Progress.md#all-visorservices-implementations-on-ftls)
   bring the application to 173 implementations (one synthesized)
   plus four descriptor-only files out of 348. [Immutable root classes](Progress.md#immutable-root-classes-on-linux-arm64)
   exercise one-word storage, strong fields and destruction in a
   stock client. [Class reference calls](Progress.md#borrowed-parameters-and-owned-class-returns)
   check borrowed and owned returns, cleanup across control flow and
   propagation of thrown errors. [Mutable class fields](Progress.md#mutable-root-class-properties-on-linux-arm64)
   support dynamic exclusivity across modules. [User deinitializers](Progress.md#user-deinitializers-on-linux-arm64)
   run before stored fields are released. [Final instance methods](Progress.md#final-instance-methods-on-linux-arm64)
   work across modules, including [multiple fields and labeled initialization](Progress.md#class-storage-and-labeled-initialization-on-linux-arm64).
   [Synchronous MainActor classes](Progress.md#synchronous-mainactor-classes-on-linux-arm64)
   now check isolation across module boundaries. [Stored integer defaults](Progress.md#stored-integer-defaults-on-linux-arm64)
   support an explicit zero-argument initializer, including for [shared MainActor
   instances](Progress.md#shared-mainactor-class-instances-on-linux-arm64).
   [Stored strings and
   setter visibility](Progress.md#stored-class-strings-and-restricted-setters)
   cover the text fields of VisorNotificationHandler. [Stored class
   callbacks](Progress.md#stored-class-callbacks) now cover invoking
   a nullary closure. [Optional record storage](Progress.md#optional-record-class-storage)
   covers its notification destination. [Observed callbacks](Progress.md#linked-visornotificationhandler)
   deliver pending records in the handler. [VisorHost and the service
   installer](Progress.md#all-visorservices-implementations-on-ftls)
   complete VisorServices. The configured Isomer facade supplies the
   [forwarded property](Progress.md#forward-isolated-static-text-properties)
   in [VisorPasteboard](Progress.md#linked-visorpasteboard).
   [Predicates on imported records](Progress.md#linked-transcriptentry-predicate)
   cover a VisorClient extension on VisorProtocol.
   Move on to MessageCache and the remaining
   VisorClient and VisorUI sources. All 28 classes in the
   audited build are final, so defer subclass dispatch.
   Test with address and thread sanitizers where supported. Then add
   suspended calls in VisorAgentServer
   and AgentServerConnection. Specify the ownership of task contexts
   before implementing suspension. Follow with Observation and imported
   View conformances, builders and property wrappers. Recheck the
   application link and affected stock conformers as each file moves.

   The HTTP default can await one throwing String-returning witness on
   Linux ARM64. Defer the separate MainActor callback forwarder until
   the owning classes can use it. The Visor
   census found that 11 of 14 first async refusals depend on stock class
   owners. Preserve the [callback test plan](Documentation/Applications.md#async-witness-forwarding)
   for when those calls become reachable.
   For each new pin, [compare language modes](Progress.md#correction-to-the-mixed-visor-language-mode)
   across the original target, both mixed Swift actions, the FTLS action
   and its generated interface before comparing results.
   Six VisorServices implementations now exercise Linux Error and
   CustomStringConvertible witnesses and shared tags for multiple empty
   cases. The [combined overlay](Documentation/Applications.md#messagecache-and-visorui)
   at `a382febf` covers ten VisorClient implementations including
   [ThreadChange](Progress.md#linked-threadchange), five
   MessageCache values including [PlacedMessage](Progress.md#linked-placedmessage)
   and five VisorUI files including [SubSessionRoute](Progress.md#linked-subsessionroute).
   Check each expansion against the
   linked headless app and tests. Check omitted arguments in a sibling
   primary, including [string array defaults](Progress.md#hidden-string-array-defaults).
   For internal members, verify calls
   from stock primary files as well as the symbol in the executable.

   Start with classes and ARC in MessageCache and imported protocol
   requirements in VisorServices. Check ownership and witness calls
   against stock Swift. Extend enum payloads to multiple associated
   values for navigation. For VisorClient and VisorUI, prioritize actor
   isolation, async and throwing calls, and Observation. Exercise
   property wrappers, opaque results and view builders in Isomer
   Storybook and Shaker as well as VisorUI. Keep the existing mixed
   builds running as each module moves across.

2. Expand the driver and selectable toolchain beyond the current
   ftls_swift_library boundary. Verify that clean builds and incremental
   edits agree on modules, diagnostics and linked behavior.
3. Grow Swift ABI interoperability in both directions. Test symbols,
   conventions and layout with the official compiler. Extend ownership
   and collections beyond ARM64 byte, integer, Boolean and String arrays.
   [Standalone arrays](Documentation/Architecture.md#bounded-arrays-in-standalone-functions)
   now cover bounded Int and record mutations and predicates capturing
   IDs and coordinates on both targets. Connecting these to unchanged
   app sources still needs native storage and importable declarations,
   actor isolation, observation and app entry point resolution.
   [Guard identifier spellings](Progress.md#preserve-identifier-spelling)
   while lookups use Swift String equality. Move symbol tables, scope
   keys, signatures and reuse checks to byte-exact keys. Restore
   decomposed identifiers when both spellings can coexist, resolve
   independently and keep distinct exports through edits.
   Both parsers retain top-level `@MainActor` locations. Resolve the
   actor identity and propagate isolation to members before checking
   cross-actor calls and emitting executor hops.
   Both parsers preserve unresolved Observation attributes for diagnostics.
   Resolve macros through imports and module identity before expansion.
   Class identity, ARC, key paths and a compatible Observation runtime
   are prerequisites for executing tracked or ignored storage.
   The initial `@main` check finds direct static candidates across
   files. Resolve imported conformances and their default implementations,
   validate access and effects, then emit the target's startup code.
   Use the [profile comparison](Documentation/Applications.md#profile-comparison-on-application-sources)
   to prioritize state storage and property wrappers for Storybook, async
   functions for VisorClient and typed JSON projections into String arrays
   for VisorProtocol. Support recursive storage for JSONValue arrays
   and dictionaries, then test the original getter and subscript bodies.
   The [connection state check](Documentation/Applications.md#standalone-connection-state-comparison)
   covers nonrecursive cases. Integrate those getters with the Visor
   overlay and recheck their callers before increasing linked coverage.
   Extend inline transforms to typed parameters and
   escaping closures. Exercise generics, protocols and builders against
   application sources. Keep Explicit and Fast available as Compatible grows.

   For Swift pointer and callback support, add addressable storage,
   typed loads and stores, and indirect calls to the shared IR. Model
   size, alignment, field offsets and argument passing for each target.
   Verify C structs passed and returned by value in both directions on
   Apple and Linux ARM64. Test Wasm32 memory layout
   separately from the [internal Swift conventions](Documentation/Architecture.md).
4. Run Storybook headless and Visor feature-map tests with successively more
   FTLS code. Compare behavior with stock Swift on the same inputs.
   Verify the [Bool binding overlay](Documentation/Applications.md#storybook-bool-bindings)
   with real headless toggle interactions, including the disabled switch,
   text updates and state persistence across rerenders.
   Continue into Isomer libraries, graphical applications and Wasm.
5. Expand the [browser Worker](Tools/BrowserWorker/README.md) in
   [Shaker](https://github.com/AttilaTheFun/shaker). The official
   compiler remains the default. In a locally staged build, select
   `?compiler=ftls` to run the original [Counter](Progress.md#counter-in-a-browser-worker)
   through a versioned Wasm view adapter with one host-owned Int.
   Prioritize Shaker's browser and Linux player and remix workflow.
   Start with Slalom's retained state and draw commands. Keep Counter
   working with the [shared screen interface](Tools/BrowserWorker/README.md#shared-screen-v2).
   The [FTV3 snapshot](Documentation/SharedViews.md) adds conditional
   views, fixed layout, color and staged multi-property actions.
   Minor 1 adds filled shapes, solid backgrounds and two navigation
   and scrolling modifiers through simple View extension methods.
   Minor 2 renders one host-supplied record array. Its ForEach
   subtrees keep their identity across edits to row order and values.
   Minor 3 preserves both binary64 components of a CGSize property
   and resolves signed offsets in the guest. Minor 4 gives a root
   GeometryReader the preview's content size, including zero on the
   first layout. Minor 5 adds staged replacement or reset of a whole
   record array. Minor 6 adds optional Bool and enum state,
   a bounded set of signed Int values and writable sizes. Complete the
   contract with dynamic row writes. The general checker
   now handles literal and optional defaults in synthesized memberwise
   initializers. The screen adapter binds typed inputs in view helpers
   and repeated child views. Stored CGFloat constants and immutable
   layout calculations use the general checker for frames and offsets.
   A reader can share a root ZStack with a solid color. The parser
   retains named member callbacks. Scalar layout methods can supply
   dimensions using the current row's Int fields. Local CGFloat updates
   and optional enum switches handle entry positions. Host-supplied
   sizes, directions and moving IDs drive conditional tile geometry.
   Child views can switch on an Int input to choose a color. Text
   supports conditional foregrounds, font sizes, weights and rounded
   design. Literal ranges lay out fixed grids. Adjacent complementary
   filters preserve keyed identities and draw order across groups.
   Extend the snapshot protocol with Shaker handling layout. Minor 6
   supports rounded board clips, card shadows, tile scale and opacity,
   safe area coverage and multiline alignment. Read-only searches use
   the existing record bank. Independent row edits now match stock
   Swift. A reset fixture stages a clear and two appends before a
   redraw. Compile the original spawn helper with typed arguments,
   searches that see earlier writes and local control flow. Support
   the labeled tuple result of `plan(_:)` and compare the game rules
   with stock Swift.
   Agree on input, lifecycle and animation operations with the host
   before implementing minor 7.
   Require deterministic move replay and a working host before calling
   Game2048 playable.
   LivingTypography needs custom document and motion state.
   Check the same source with official Swift. Preserve the trusted
   preview interface. Keep shared guests free of imports. Validate the
   version, memory and operation bounds before replacing a working view.
   Represent host services as explicit requests and responses.
   Use the [Float batch adapter](Tools/BrowserWorker/README.md#batch-an-ordinary-swift-function)
   for geometry. The [literal modifier interface](Tools/BrowserWorker/README.md#specialize-a-chain-of-value-returning-methods)
   specializes ordinary Swift calls into a versioned command table.
   Inspector values can now [select an entire chain](Tools/BrowserWorker/README.md#selecting-a-chain-at-runtime)
   without recompilation. The Swift host can decode the same operations
   as the browser. Test a native Wasm runtime on device, support generic
   protocol witnesses and verify scene identity, inspector values and
   undo across replacements.
   Validate new state layouts before migrating a copy, then commit
   the whole edit or keep the prior version. Evaluate opt-in native
   replacement on hosts that permit executable code.
## Performance after application compatibility

The [first headless comparison](Documentation/HeadlessResults.md) improved
isolated edits in partial builds. Neither whole application built faster.
Keep correctness runs independent of timing windows. When performance
work resumes, use the [alternating runner](Documentation/Applications.md#paired-application-measurements)
in a quiet window. The [expanded comparison](Documentation/HeadlessResults.md#expanded-headless-verification)
pins 14 Storybook and 30 Visor declarations. Later checks cover
[17 Storybook declarations](Documentation/HeadlessResults.md#storybook-geometry)
and [37 Visor declarations](Documentation/HeadlessResults.md#visor-client-and-interface-helpers).
Recheck stock baselines after pin changes and distinguish original bodies
from projections and forwarding code.

Compare QR remainder before and after the ARM64 leaf changes. Separate
compiler work, module import and emission, linking and Bazel overhead.
Record reuse after edits and the cost of relinking. For Shaker, measure
compressed download size, startup, peak memory and edit-to-render time.

## C and Objective-C

Build the frontends in Swift. Give each language its own semantic checks
and lower into the same IR, optimizer and code generators. Use Clang as
a reference in tests. Diagnose unsupported input without invoking a
fallback compiler. Start each frontend with a runnable example. Extend
coverage alongside later steps so full C17 support does not delay
Objective-C interoperability.

6. **Import C headers into Swift.** This lets Swift applications call
   existing libraries before FTLS can compile their implementations.
   Start with includes, guards, macros, conditional compilation, typedefs,
   enums, records, function declarations and module maps. Import Isomer's
   [greeter header](https://github.com/AttilaTheFun/isomer/blob/66fcdc2fdf8b26561874a2d35164efa8038107ed/examples/swift_ffi/c/host/run.h)
   and call `run_greeter_compiled()` from FTLS Swift. Work toward opening
   and closing an in-memory SQLite database through the headers used by
   `swift_sql`. Cache compact, memory-mappable interfaces. Test reuse
   across Swift edits and invalidation on transitive header, macro,
   search path, SDK and target changes.
7. **Compile C on ARM64 and Wasm.** Reuse the preprocessor and declaration
   parser. Compile Isomer's [smoke.c](https://github.com/AttilaTheFun/isomer/blob/66fcdc2fdf8b26561874a2d35164efa8038107ed/examples/swift_ffi/c/host/smoke.c)
   on ARM64 and link it to the existing C++ driver. Count only the C
   entry point as FTLS coverage. Run shared C fixtures on ARM64 and
   Wasm32, including pointer arithmetic, callbacks, globals and static
   initialization. Expand toward C11 and C17 with unions, bitfields,
   variadic calls and atomics. Compare defined behavior and ABI with
   Clang, then measure compile time, peak memory and runtime against
   Clang, GCC, TinyCC, Zig and FTLC where they support the same workload.
8. **Import Objective-C APIs and send messages on Apple ARM64.** Extend
   header importing for classes, protocols, categories, nullability,
   ownership annotations and Swift names. Use Apple's runtime for
   dispatch. Call an existing Objective-C fixture from FTLS Swift and
   compare selectors, results and object lifetimes with stock Swift.
   Expand to selected SDK APIs, including block callbacks and bridging.
9. **Compile Objective-C implementations.** Reuse the C frontend and
   emit class, protocol, category and selector metadata in Mach-O.
   Implement ARC, weak references, autorelease pools, escaping blocks
   and exception cleanup. Test stock callers with FTLS classes and FTLS
   callers with stock classes. Track SDK header coverage separately from
   executable behavior. Objective-C on Wasm would need a runtime of its own.
10. **Integrate mixed-language builds.** Expose the frontends through the
    in-memory Swift package and thin command-line drivers. Add selectable
    Bazel toolchains and extend the [incremental linker](Documentation/Linking.md)
    to reuse unchanged code and data across language boundaries. Verify
    that a body edit, a public header edit and a record layout change
    rebuild the right dependents and produce the same behavior as a clean
    build. Report compiler and linker time separately, including which
    sources each toolchain compiled. Once C can run in the browser, add
    a C example to Shaker using the same in-memory Wasm compiler.

## Self-hosting and verification

Work toward Swift self-hosting and toolchain distribution alongside the
C and Objective-C work. Bootstrap with stock Swift, then use FTLS to
rebuild itself and run the same suites with both compilers.

After ordinary Swift compatibility improves, extend the optional verifier.
Keep reviewed contracts in separate files outside the implementation.
Explore proof certificates and richer conditions without slowing down
unannotated builds.
