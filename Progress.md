# Milestone 1 · Swift to WebAssembly

Implementation and local verification on Nimbus completed 2026-12-26.
Manager owns workflow installation and merge. Check the milestone PR for
the current hosted CI and review state.

- [x] Shared SwiftPM and Bazel targets, library and swiftc executable
- [x] SwiftSyntax adapter, file-local AST, declaration index and Explicit checker
- [x] Typed stack IR, integer simplifications and direct Wasm emission
- [x] Incremental file and body caches, diagnostics, CLI and JSON lines server
- [x] Independent execution, differential tests and benchmark report
- [x] Embedding, language, architecture and roadmap documentation

## Evidence

The last implementation commit tested was 56f6f4e. On Nimbus Linux arm64
with Swift 6.4.2, SwiftPM and Bazel 9.1.1 passed `swift Tools/CI.swift`
in the Swift development image and the shared CI image. Each ran nine
Swift Testing groups, including 26 invalid programs, a 1,500-term expression
and session invalidation. Both build systems exercised the CLI, server,
Swift oracle and Node engine, with 5,248 integer cases per optimization
mode. The development lease also used WABT 1.0.34. A separate SwiftPM
consumer compiled a doubling function and a two-file edit. Node returned
42 and 43 respectively. See [measurements](Documentation/Benchmarks.md).

## Follow-up

Profile parser and tree conversion separately. Extend differential tests as
the subset expands. ARM64, application frameworks, full Swift ABI support
and self-hosting are [future milestones](Documentation/Architecture.md).
