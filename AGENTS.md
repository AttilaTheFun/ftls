# Working on FTLS

- Follow /Volumes/Sources/AGENTS.md on Logan's machines. Build and test in
  the agent container. Keep the host Studio build-free.
- CI has one pre-merge job and one manually triggered release preparation
  job. Each runs in one Nimbus container without external leases or VMs.
- Use the existing checkout, feature branches and PRs. Send Manager the
  tested head SHA for merge. Send workflow patches to Manager separately.
- Write tools in Swift. Keep SwiftPM and Bazel targets on the same sources.
  Run both test suites and independent Wasm execution before handoff.
- Keep the compiler library usable in memory. Never invoke another compiler
  or linker to implement compilation. Reject unsupported Swift with diagnostics.
- Update Progress.md with verification evidence and remaining work.
