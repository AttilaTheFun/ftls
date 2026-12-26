# Working on FTLS

- Follow /Volumes/Sources/AGENTS.md on Logan's machines. Build and test only
  on Nimbus leases and release them promptly. Keep the Studio build-free.
- Use the existing checkout, feature branches and PRs. Send Manager the
  tested head SHA for merge. Send workflow patches to Manager separately.
- Write tools in Swift. Keep SwiftPM and Bazel targets on the same sources.
  Run both test suites and independent Wasm execution before handoff.
- Keep the compiler library usable in memory. Never invoke another compiler
  or linker to implement compilation. Reject unsupported Swift with diagnostics.
- Update Progress.md with verification evidence and remaining work.
