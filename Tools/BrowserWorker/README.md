# Running FTLS in a browser Worker

This opt-in check builds the compiler library as a Swift WASI reactor. A
Chromium Worker loads it once, compiles four Swift edits in memory and
returns each Wasm module or diagnostic. The page instantiates the module
and calls `radius(Float, Float) -> Float`. A bad edit keeps the last
working function. The fourth edit checks recovery in the same Worker.

Run from the repository root with a Swift toolchain on PATH, its matching
WASI SDK, Node, Playwright Core and Chromium. The argument is the directory
containing `swift-sdk.json`, `swift.xctoolchain` and `WASI.sdk`. Set
`NODE_PATH` to the directory containing `playwright-core`. Set `CHROMIUM`
to the browser executable if Playwright's own browser is unavailable.

```sh
NODE_PATH=/path/to/node_modules CHROMIUM=/path/to/chromium \
    swift Tools/BrowserWorker/Check.swift /path/to/wasm32-unknown-wasip1
```

The check uses the host Swift compiler to build the reactor once. The
browser receives the reactor and Worker script from a local server on
loopback. Edited source and generated modules stay in the browser. Each
edit uses a fresh FTLS compilation. The test only exercises trusted,
synchronous, scalar Swift. It provides no filesystem or app SDK, and
does not exercise incremental compilation, UI state or native hot reload.

The in-memory protocol assumes one outstanding request. The Worker copies
the result out of Wasm memory before returning control to Swift, so a
later edit can reuse that memory. The test uses an unoptimized compiler
build and measures neither download size nor performance.
