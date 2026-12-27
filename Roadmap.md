# FTLS application roadmap

The [first headless comparison](Documentation/HeadlessResults.md) measured
partial Storybook and Visor builds. Both improved isolated edit compilation.
Neither improved whole-application build times. The next steps follow from those measurements.

1. Repeat the [expanded correctness runs](Documentation/HeadlessResults.md#expanded-headless-verification)
   on a quiet machine with the [alternating runner](Documentation/Applications.md#paired-application-measurements).
   Compare QR remainder before and after the ARM64 leaf changes. Separate
   worker compiler phases, Swift module import, link and Bazel overhead.
   The quiet comparison pins 14 Storybook and 30 Visor declarations.
   Later [Storybook checks](Documentation/HeadlessResults.md#storybook-geometry)
   cover 17 linked declarations and compare three new layouts at two sizes.
   The [Visor helper checks](Documentation/HeadlessResults.md#visor-client-and-interface-helpers)
   cover 37 linked declarations, including direct tests of seven new helpers.
   Increase the number of original function bodies per worker request.
   Use declaration probes and the actual app actions to select candidates.
   Recheck the unmodified Swift baseline whenever pins change. Use
   the linked coverage report to count original declarations separately
   from projection and forwarding code.
2. Expand the driver and selectable toolchain beyond the current
   ftls_swift_library boundary. Reuse the same host interface across body
   edits. Investigate the cost of mandatory whole-program relinks.
3. Grow Swift ABI interoperability in both directions. Test symbols,
   conventions and layout with the official compiler. Extend ownership
   and collections beyond ARM64 byte, integer, Boolean and String arrays.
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
4. Run Storybook headless and Visor feature-map tests with successively more
   FTLS code. Compare end-to-end and compiler-only results on matching inputs.
   Verify the [Bool binding overlay](Documentation/Applications.md#storybook-bool-bindings)
   with real headless toggle interactions, including the disabled switch,
   text updates and state persistence across rerenders.
   Continue into Isomer libraries, graphical applications and Wasm.
5. Try FTLS as the Playground app’s in-browser Swift compiler. Establish
   the current LLVM download size, time to first runnable program and
   edit latency. Verify the same examples with FTLS emitting Wasm in
   memory before removing LLVM from the page.
6. Progress toward self-hosting and toolchain distribution.

After ordinary Swift compatibility improves, extend the optional verifier.
Keep reviewed contracts in separate files outside the implementation.
Explore proof certificates and richer conditions without slowing down
unannotated builds.
