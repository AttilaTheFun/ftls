# FTLS application roadmap

1. Inventory the real Swift actions, files, declarations and unsupported
   syntax in Storybook, then Visor. Measure official builds before changing
   toolchains. Keep raw syntax frequency separate from compiler failures.
2. Select FTLS in Bazel, consume Swift driver inputs and produce native
   objects, module interfaces and provenance. Exercise workers and edited
   builds. Preserve the stock path for explicitly chosen dependencies.
3. Grow Swift ABI interoperability in both directions. Test symbols,
   conventions and layout with the official compiler. Extend ownership,
   collections, generics, protocols, closures and result builders against
   application sources. Keep Explicit and Fast available as Compatible grows.
4. Run Storybook headless and Visor feature-map tests with successively more
   FTLS code. Compare end-to-end and compiler-only results on matching inputs.
   Continue into Isomer libraries, graphical applications and Wasm.
5. Progress toward self-hosting and toolchain distribution.

After ordinary Swift compatibility improves, extend the optional verifier.
Keep reviewed contracts in separate files outside the implementation.
Explore proof certificates and richer conditions without slowing down
unannotated builds.
