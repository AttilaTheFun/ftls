# Application compatibility

The optional Reference package contains a source inventory tool. Run it
on the ordered Swift inputs of one target, including generated files.
For example, from the FTLS root on a Linux build machine:

```sh
swift run --package-path Reference Compatibility --module Examples Examples/*.swift
swift run --package-path Reference Compatibility --module Examples --json --target wasm Examples/*.swift
```

The tool independently counts SwiftSyntax nodes and tries FTLS Fast
compilation. It records the first actual diagnostic for each file and
the first for the combined module. A standalone failure may just mean
a dependency lives in another file. Conversely, two files that compile
alone may conflict when compiled together. Use `--require-build` for a
nonzero exit if the combined module fails.

Counts include every conditional branch before macro expansion. Lines
are physical LF-delimited lines including comments and blank lines.
Functions are explicit `func` declarations including local functions,
excluding accessors, closures and initializers. Initializers have their
own count. Attributes are counted by spelling since only the declaring
module can distinguish macros from property wrappers. Syntax counts
measure prevalence, not the number of compiler errors. In particular a
struct or an array literal need not fail. The tool records syntax errors
reported by SwiftSyntax even if FTLS accepts the source.

A successful compile probe alone does not establish application coverage.
Count only implementations that were emitted by FTLS and linked into the
tested application. Track library declarations, generated source and
official Swift modules separately.
